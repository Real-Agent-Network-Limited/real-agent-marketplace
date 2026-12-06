-- 0037-routine-starts-on-item
-- base: 5d8750c
-- A routine starts from what arrives. A routine's start node, in the Routines scope, may hold on_item, the items that start it: their
-- source, the domains they come from, and words in their title or text. Triage marks an item whose start's on_item
-- holds it as action, with the routine it starts, and the new items give that routine to each person who may read it.
-- The same text is in setup.sql. Safe to run twice. Run as the postgres login.

-- ===================================================================
-- 8au. Routines that start from what arrives. Upgrade 0037-routine-starts-on-item.
-- ===================================================================

-- Whether a scope is the Routines scope, the one scope whose routines an on_item start holds for.
create or replace function okb_private.is_routines_scope(p_scope uuid) returns boolean
language sql stable security definer set search_path=pg_catalog as $$
 select exists (select 1 from okb.scope where scope_id=p_scope and code='routines')
$$;
revoke all on function okb_private.is_routines_scope(uuid) from public, anon, authenticated;
grant execute on function okb_private.is_routines_scope(uuid) to okb_identity, okb_writer;

-- A save's checks, as before, and a routine's start node's on_item: the incoming items that start the routine,
-- {source, from_domains, subject_words, text_words}. source is mail, calendar, file or any, and each list holds at most
-- 50 texts of 1 to 200 characters. No other node holds on_item, and only a model in the Routines scope does.
grant create on schema okb_private to okb_writer;
set role okb_writer;
CREATE OR REPLACE FUNCTION okb_private.validate_shape(p jsonb)
 RETURNS void
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'pg_catalog'
 SET "TimeZone" TO 'UTC'
 SET "DateStyle" TO 'ISO,YMD'
AS $function$
declare b jsonb; x jsonb; k text; g jsonb; dt date; o jsonb;
begin
 perform okb_private.require_object(p,array['request_id','record_id','scope_id','kind','expected_previous_version_id','title','payload','links','reason']);
 if octet_length(p::text)>262144 then raise exception 'Save request exceeds 256 KiB' using errcode='22023'; end if;
 foreach k in array array['request_id','record_id','scope_id'] loop
  perform okb_private.require_text(p,k,false,36,true); perform (p->>k)::uuid;
 end loop;
 perform okb_private.require_text(p,'expected_previous_version_id',true,36,true);
 if p->>'expected_previous_version_id' is not null then perform (p->>'expected_previous_version_id')::uuid; end if;
 perform okb_private.require_text(p,'title',false,500,true);
 perform okb_private.require_text(p,'reason',false,4000,true);
 perform okb_private.require_text(p,'kind',false,20,true);
 perform okb_private.require_array(p,'links',200);
 for x in select value from jsonb_array_elements(p->'links') loop
  perform okb_private.require_object(x,array['target_version_id','relation'],array['locator','note']);
  perform okb_private.require_text(x,'target_version_id',false,36,true); perform (x->>'target_version_id')::uuid;
  if coalesce(x->>'relation','') not in ('supports','describes','parent','depends_on') then raise exception 'Invalid link relation' using errcode='22023'; end if;
  if x ? 'locator' then perform okb_private.require_text(x,'locator',true,2000); end if;
  if x ? 'note' then perform okb_private.require_text(x,'note',true,4000); end if;
 end loop;
 b:=p->'payload';
 case p->>'kind'
 when 'activity' then
  perform okb_private.require_object(b,array['activity_kind','description','completion_requirements','state','baseline_start_at','baseline_finish_at','forecast_start_at','forecast_finish_at','blockers','external_references','completion_note'],array['owner_actor_id','owner_label','index','task_type','assignee_actor_id','properties']);
  if coalesce(b->>'activity_kind','') not in ('plan','task') then raise exception 'Invalid activity kind or state' using errcode='22023'; end if;
  if b ? 'assignee_actor_id' and b->'assignee_actor_id'<>'null'::jsonb then
   if b->>'activity_kind'<>'task' then raise exception 'Only a task has an assignee' using errcode='22023'; end if;
   perform okb_private.require_text(b,'assignee_actor_id',false,36,true); perform (b->>'assignee_actor_id')::uuid;
  end if;
  if b ? 'owner_actor_id' and b->'owner_actor_id'<>'null'::jsonb then
   perform okb_private.require_text(b,'owner_actor_id',false,36,true); perform (b->>'owner_actor_id')::uuid;
  end if;
  if b ? 'index' then
   perform okb_private.require_text(b,'index',false,20,true);
   if (b->>'index') ~ '[[:cntrl:]]' then raise exception 'An activity index is one line' using errcode='22023'; end if;
  end if;
  if b ? 'task_type' then
   if b->>'activity_kind'<>'task' then raise exception 'Only a task has a task type' using errcode='22023'; end if;
   if coalesce(b->>'task_type','') not in ('work','deliverable','blocker') then raise exception 'Task types are work, deliverable and blocker' using errcode='22023'; end if;
  end if;
  if coalesce(b->>'state','') not in ('pending','in_progress','paused','completed','cancelled') then
   raise exception 'Activity states are pending, in_progress, paused, completed and cancelled' using errcode='22023';
  end if;
  foreach k in array array['description','completion_requirements','completion_note'] loop perform okb_private.require_text(b,k); end loop;
  if b ? 'owner_label' then perform okb_private.require_text(b,'owner_label',true,200); end if;
  foreach k in array array['baseline_start_at','baseline_finish_at','forecast_start_at','forecast_finish_at'] loop perform okb_private.iso_time(b,k); end loop;
  if okb_private.iso_time(b,'baseline_start_at')>okb_private.iso_time(b,'baseline_finish_at') or
     okb_private.iso_time(b,'forecast_start_at')>okb_private.iso_time(b,'forecast_finish_at') then
   raise exception 'Start must not follow finish' using errcode='22023';
  end if;
  perform okb_private.require_array(b,'blockers',20);
  for x in select value from jsonb_array_elements(b->'blockers') loop
   perform okb_private.require_object(x,array['blocker_id','description']);
   perform okb_private.require_text(x,'blocker_id',false,36,true); perform (x->>'blocker_id')::uuid;
   perform okb_private.require_text(x,'description',false,4000,true);
  end loop;
  if exists(select 1 from jsonb_array_elements(b->'blockers') v group by v->>'blocker_id' having count(*)>1) then raise exception 'Duplicate blocker ID' using errcode='22023'; end if;
  perform okb_private.require_array(b,'external_references',10);
  for x in select value from jsonb_array_elements(b->'external_references') loop
   perform okb_private.require_object(x,array['label','reference']);
   perform okb_private.require_text(x,'label',false,200,true);
   perform okb_private.require_text(x,'reference',false,2000,true);
   perform okb_private.validate_reference('external_references.reference',x->>'reference');
  end loop;
 when 'decision' then
  perform okb_private.require_object(b,array['question','alternatives','decision','rationale','decided_on'],array['properties']);
  foreach k in array array['question','decision','rationale'] loop perform okb_private.require_text(b,k); end loop;
  perform okb_private.require_array(b,'alternatives',10);
  for x in select value from jsonb_array_elements(b->'alternatives') loop
   if jsonb_typeof(x)<>'string' or length(x#>>'{}')>1000 then raise exception 'Invalid alternative' using errcode='22023'; end if;
  end loop;
  if b->'decided_on'<>'null'::jsonb then
   perform okb_private.require_text(b,'decided_on',false,10,true);
   if (b->>'decided_on') !~ '^\d{4}-\d{2}-\d{2}$' then raise exception 'Invalid decision date' using errcode='22023'; end if;
   dt:=(b->>'decided_on')::date;
  end if;
  if b->>'decision'='' and b->'decided_on'<>'null'::jsonb then raise exception 'Undecided question cannot have decision date' using errcode='22023'; end if;
 when 'evidence' then
  perform okb_private.require_object(b,array['summary','source_reference','source_date','standing','limitations'],array['file_sha256','properties']);
  foreach k in array array['summary','limitations'] loop perform okb_private.require_text(b,k); end loop;
  perform okb_private.require_text(b,'source_reference',true,2000);
  perform okb_private.validate_reference('source_reference',b->>'source_reference');
  if b->'source_date'<>'null'::jsonb then
   perform okb_private.require_text(b,'source_date',false,10,true);
   if (b->>'source_date') !~ '^\d{4}-\d{2}-\d{2}$' then raise exception 'Invalid source date' using errcode='22023'; end if;
   dt:=(b->>'source_date')::date;
  end if;
  if coalesce(b->>'standing','') not in ('stated','observed','unverified') then raise exception 'Invalid evidence standing' using errcode='22023'; end if;
  if b ? 'file_sha256' and (jsonb_typeof(b->'file_sha256') is distinct from 'string' or (b->>'file_sha256') !~ '^[0-9a-f]{64}$') then raise exception 'Invalid file checksum' using errcode='22023'; end if;
 when 'model' then
  perform okb_private.require_object(b,array['model_kind','source_version','source_status','description','graph'],array['properties']);
  if coalesce(b->>'model_kind','') not in ('observed_current','proposed_target') then raise exception 'Invalid model kind' using errcode='22023'; end if;
  foreach k in array array['source_version','source_status','description'] loop perform okb_private.require_text(b,k); end loop;
  g:=b->'graph';
  perform okb_private.require_object(g,array['format_version','nodes','edges']);
  if g->'format_version' is distinct from '1'::jsonb then raise exception 'Unsupported graph format' using errcode='22023'; end if;
  perform okb_private.require_array(g,'nodes',1000); perform okb_private.require_array(g,'edges',5000);
  for x in select value from jsonb_array_elements(g->'nodes') loop
   perform okb_private.require_object(x,array['id','type','label','attributes']);
   perform okb_private.require_text(x,'id',false,100,true); perform okb_private.require_text(x,'type',false,100,true);
   perform okb_private.require_text(x,'label',false,500);
   if jsonb_typeof(x->'attributes') is distinct from 'object' then raise exception 'Node attributes must be an object' using errcode='22023'; end if;
  end loop;
  if exists(select 1 from jsonb_array_elements(g->'nodes') n group by n->>'id' having count(*)>1) then raise exception 'Duplicate graph node ID' using errcode='22023'; end if;
  for x in select value from jsonb_array_elements(g->'edges') loop
   perform okb_private.require_object(x,array['id','source','target','type','attributes']);
   foreach k in array array['id','source','target','type'] loop perform okb_private.require_text(x,k,false,100,true); end loop;
   if jsonb_typeof(x->'attributes') is distinct from 'object' then raise exception 'Edge attributes must be an object' using errcode='22023'; end if;
   if not exists(select 1 from jsonb_array_elements(g->'nodes') n where n->>'id'=x->>'source') or
      not exists(select 1 from jsonb_array_elements(g->'nodes') n where n->>'id'=x->>'target') then raise exception 'Missing graph endpoint' using errcode='22023'; end if;
  end loop;
  if exists(select 1 from jsonb_array_elements(g->'edges') e group by e->>'id' having count(*)>1) then raise exception 'Duplicate graph edge ID' using errcode='22023'; end if;
  -- A routine's start node may hold on_item, the incoming items that start it, and no other node holds it.
  for x in select value from jsonb_array_elements(g->'nodes') where value->'attributes' ? 'on_item' loop
   if x->>'type' is distinct from 'start' then raise exception 'on_item belongs on a routine''s start node alone' using errcode='22023'; end if;
   if not okb_private.is_routines_scope((p->>'scope_id')::uuid) then
    raise exception 'A start holds on_item only in a routine saved in the Routines scope. Save the routine there.' using errcode='22023'; end if;
   o:=x->'attributes'->'on_item';
   if jsonb_typeof(o) is distinct from 'object' then raise exception 'A start''s on_item is an object' using errcode='22023'; end if;
   if exists(select 1 from jsonb_object_keys(o) z where z not in ('source','from_domains','subject_words','text_words')) then
    raise exception 'A start''s on_item holds source, from_domains, subject_words and text_words alone' using errcode='22023'; end if;
   if o ? 'source' and (jsonb_typeof(o->'source') is distinct from 'string' or o->>'source' not in ('mail','calendar','file','any')) then
    raise exception 'A start''s on_item source is mail, calendar, file or any' using errcode='22023'; end if;
   foreach k in array array['from_domains','subject_words','text_words'] loop
    if o ? k and (jsonb_typeof(o->k) is distinct from 'array' or jsonb_array_length(o->k)>50 or exists(select 1 from jsonb_array_elements(o->k) e
      where jsonb_typeof(e) is distinct from 'string' or length(btrim(e#>>'{}')) not between 1 and 200)) then
     raise exception 'A start''s on_item % is a list of at most 50 texts, each of 1 to 200 characters',k using errcode='22023'; end if;
   end loop;
  end loop;
 else raise exception 'Unknown record kind' using errcode='22023';
 end case;
 -- Any kind may carry properties, an object of any keys: a source's detail, the entities a record is about as
 -- source_keys, and what Data mapper learned.
 if b ? 'properties' and jsonb_typeof(b->'properties') is distinct from 'object' then raise exception 'Invalid properties' using errcode='22023'; end if;
end $function$
;
reset role;
revoke create on schema okb_private from okb_writer;

-- Whether a start's on_item holds an item: its source and object, whether it is a file's new text, who it is from, its
-- title and its text. source is mail for an email system's messages, calendar for a calendar's events, file for a file,
-- and any for every item; left out, it is any. from_domains holds the item when its sender's address is at one of them
-- or under one. subject_words holds it when its title holds one of them, and text_words when its title or text holds one,
-- in any case. Every list on_item holds must hold the item, an empty list holds every item, and an on_item whose lists
-- are all empty holds none.
create or replace function okb_private.on_item_holds(p_on jsonb, p_source text, p_object text, p_file boolean, p_from text,
 p_title text, p_text text) returns boolean
language plpgsql immutable set search_path=pg_catalog as $$
declare kind text; addr text; dom text; lists jsonb:='{}'::jsonb; k text; v text[];
begin
 if jsonb_typeof(p_on) is distinct from 'object' then return false; end if;
 kind:=case when p_file then 'file'
  when p_object='messages' and p_source ~ '(^|_)(g?mail|email|outlook|inbox)(_|$)' then 'mail'
  when p_object='events' and p_source ~ '(^|_)calendar(_|$)' then 'calendar' else 'other' end;
 if coalesce(p_on->>'source', 'any') not in ('any', kind) then return false; end if;
 addr:=lower(coalesce(substring(coalesce(p_from, '') from '^.*<\s*([^<>\s]+@[^<>\s]+)\s*>'),
  substring(coalesce(p_from, '') from '([^\s<>"'',;:()]+@[^\s<>"'',;:()]+)'), ''));
 dom:=split_part(addr, '@', 2);
 foreach k in array array['from_domains','subject_words','text_words'] loop
  v:=array(select lower(btrim(e)) from jsonb_array_elements_text(case when jsonb_typeof(p_on->k)='array' then p_on->k else '[]'::jsonb end) e
   where btrim(e)<>'');
  if cardinality(v)=0 then continue; end if;
  lists:=lists||jsonb_build_object(k, true);
  if k='from_domains' and not exists(select 1 from unnest(v) d where dom<>'' and (dom=ltrim(d, '@') or right(dom, length(ltrim(d, '@'))+1)='.'||ltrim(d, '@'))) then
   return false; end if;
  if k='subject_words' and not exists(select 1 from unnest(v) w where strpos(lower(coalesce(p_title, '')), w)>0) then return false; end if;
  if k='text_words' and not exists(select 1 from unnest(v) w where strpos(lower(coalesce(p_title, '')||' '||coalesce(p_text, '')), w)>0) then
   return false; end if;
 end loop;
 return lists<>'{}'::jsonb;
end $$;

-- The routines in force in the Routines scope whose start holds on_item: each model's latest version, by its record id and title, with the
-- on_item of each of its starts that holds one, in the order of their titles. With p_reader, only the models the
-- signed-in person may read.
create or replace function okb_private.item_routines(p_reader boolean) returns table(record_id uuid, title text, on_item jsonb)
language sql stable security definer set search_path=pg_catalog as $$
 select r.record_id, v.title, n->'attributes'->'on_item'
 from okb.record r
 cross join lateral (select x.title, x.payload from okb.record_version x where x.record_id=r.record_id order by x.change_no desc limit 1) v
 cross join lateral jsonb_array_elements(case when jsonb_typeof(v.payload->'graph'->'nodes')='array' then v.payload->'graph'->'nodes' else '[]'::jsonb end) n
 where r.kind='model' and r.deleted_at is null and n->>'type'='start' and jsonb_typeof(n->'attributes'->'on_item')='object'
  and r.scope_id=(select scope_id from okb.scope where code='routines')
  and (not p_reader or okb_private.can_read_record(r.record_id))
 order by lower(v.title), r.record_id
$$;

-- The routine a new item starts, as {record_id, title}: the first routine in force by title whose start's on_item holds
-- it, among those the signed-in person may read with p_reader. Null when none does, or for an email the person sent.
create or replace function okb_private.item_routine(p_item_id uuid, p_reader boolean) returns jsonb
language sql stable security definer set search_path=pg_catalog as $$
 select jsonb_build_object('record_id', r.record_id, 'title', r.title)
 from okb_private.new_item i cross join okb_private.item_routines(p_reader) r
 where i.item_id=p_item_id and not i.sent
  and okb_private.on_item_holds(r.on_item, i.source, i.object, i.object_id is not null, i.label->>'from', i.label->>'title', i.text)
 order by lower(r.title), r.record_id limit 1
$$;
revoke all on function okb_private.on_item_holds(jsonb,text,text,boolean,text,text,text), okb_private.item_routines(boolean),
 okb_private.item_routine(uuid,boolean) from public, anon, authenticated;

-- Keeps what triage says of an item, as before, with the routine it starts. An item that starts a routine is action,
-- and its triage holds routine, {record_id, title}.
create or replace function okb_private.save_triage(p_item_id uuid, p_triage jsonb) returns jsonb
language plpgsql volatile security definer set search_path=pg_catalog as $$
declare i okb_private.new_item; t jsonb; due date; cls text:=p_triage->>'class'; withheld integer:=0; rt jsonb; given text;
begin
 if jsonb_typeof(coalesce(p_triage, 'null'))<>'object' then raise exception 'Triage is a JSON object' using errcode='22023'; end if;
 select * into i from okb_private.new_item where item_id=p_item_id for update;
 if i.item_id is null then raise exception 'No new item has the id %', p_item_id using errcode='22023'; end if;
 -- An item the intake found suspect stays suspect, whatever its triage says: the text it was read from may argue otherwise.
 if jsonb_typeof(i.suspect)='array' and jsonb_array_length(i.suspect)>0 then cls:='suspect';
 elsif i.sent and coalesce(cls, '') not in ('promise','noise') then
  raise exception 'A sent email''s class is promise or noise' using errcode='22023';
 elsif not i.sent and coalesce(cls, '') not in ('action','know','noise','suspect') then
  raise exception 'Triage''s class is action, know, noise or suspect, and promise only for an email the person sent' using errcode='22023'; end if;
 -- The routine the item starts: the one p_triage names, which must be in force with an on_item start that holds the
 -- item, or none when it names null; when it names none, the first routine in force by title whose start holds it. A
 -- suspect item and an email the person sent start none. An item that starts one is action.
 if jsonb_typeof(p_triage->'routine') not in ('string','object','null') then
  raise exception 'Triage''s routine is a routine''s record id, or null' using errcode='22023'; end if;
 given:=case jsonb_typeof(p_triage->'routine') when 'string' then p_triage->>'routine' when 'object' then p_triage->'routine'->>'record_id' end;
 if given is not null then
  select jsonb_build_object('record_id', r.record_id, 'title', r.title) into rt from okb_private.item_routines(false) r
  where r.record_id::text=lower(btrim(given)) and okb_private.on_item_holds(r.on_item, i.source, i.object, i.object_id is not null,
   i.label->>'from', i.label->>'title', i.text) limit 1;
  if rt is null then raise exception 'Triage''s routine is a routine in force in the Routines scope whose start''s on_item holds the item' using errcode='22023'; end if;
 elsif not (p_triage ? 'routine') then rt:=okb_private.item_routine(p_item_id, false);
 end if;
 if cls='suspect' or i.sent then rt:=null; end if;
 if rt is not null then cls:='action'; end if;
 if jsonb_typeof(coalesce(p_triage->'summary', '""'::jsonb))<>'string' or jsonb_typeof(coalesce(p_triage->'why', 'null'::jsonb)) not in ('string','null')
  or jsonb_typeof(coalesce(p_triage->'related', '[]'::jsonb))<>'array' then
  raise exception 'Triage''s summary and why are text, and related is a list' using errcode='22023'; end if;
 begin due:=nullif(p_triage->>'due', '')::date;
 exception when others then raise exception 'Triage''s due is a date, as YYYY-MM-DD' using errcode='22023';
 end;
 if cls='promise' and due is null then raise exception 'A promise names its due date' using errcode='22023'; end if;
 t:=jsonb_build_object('class', cls, 'summary', coalesce(okb_private.item_line(p_triage->>'summary', 160), ''),
  'why', okb_private.item_line(p_triage->>'why', 240), 'due', due, 'related', coalesce(p_triage->'related', '[]'::jsonb), 'triaged_at', now())
  ||case when rt is not null then jsonb_build_object('routine', rt) else '{}'::jsonb end;
 update okb_private.new_item set triage=t, text=null, released_at=coalesce(released_at, now()), triage_failed_at=null,
  history=history or (sent and cls='noise')
 where item_id=p_item_id returning * into i;
 if cls='suspect' and i.object_id is null then
  update file_search.chunk c set withheld=true
  from file_search.file_version v, okb.scope s
  where s.scope_id=i.scope_id and v.bucket_id=s.code and c.version_id=v.version_id and not c.withheld
   and starts_with(v.name, okb.okb_attachment_folder(i.source, i.key));
  get diagnostics withheld=row_count;
  -- What the graph reader already read from those files is taken out of the graph, with each entity and relation
  -- nothing else supports, so no view of the graph shows it.
  delete from file_search.entity_source x using file_search.chunk c, file_search.file_version v, okb.scope s
  where x.chunk_id=c.chunk_id and c.withheld and v.version_id=c.version_id and s.scope_id=i.scope_id and v.bucket_id=s.code
   and starts_with(v.name, okb.okb_attachment_folder(i.source, i.key));
  delete from file_search.relation_source x using file_search.chunk c, file_search.file_version v, okb.scope s
  where x.chunk_id=c.chunk_id and c.withheld and v.version_id=c.version_id and s.scope_id=i.scope_id and v.bucket_id=s.code
   and starts_with(v.name, okb.okb_attachment_folder(i.source, i.key));
  perform file_search.delete_unsupported();
  -- Nothing of those files waits for a vector or a reading any more, so their embed and connections jobs end.
  update okb_private.job j set state='done', finished_at=clock_timestamp(),
   result=jsonb_build_object('closed_by', 'okb', 'reason', 'The file is withheld: triage found its email suspect')
  where j.kind in ('embed','connections') and (j.state='waiting' or (j.state='claimed' and not okb_private.job_claim_holds(j.claimed_at)))
   and j.payload->>'file' in (select v.object_id::text from file_search.file_version v join okb.scope s on s.code=v.bucket_id
    where s.scope_id=i.scope_id and v.object_id is not null and starts_with(v.name, okb.okb_attachment_folder(i.source, i.key)));
 end if;
 return jsonb_build_object('item_id', i.item_id, 'class', t->>'class', 'history', i.history, 'withheld', withheld, 'routine', rt);
end $$;

-- Keeps what triage says of one item, as okb_private.save_triage does, only for the person holding a live claim on a
-- triage job whose items list it, while the item is untriaged and in a scope where they may read and change files. The
-- routine it names is one the person may read; when it names none, the first the person may read whose start holds the
-- item is kept. A refusal is logged.
create or replace function okb.okb_save_triage(p_item_id uuid, p_triage jsonb) returns jsonb
language plpgsql volatile security definer set search_path=pg_catalog as $$
declare a okb.actor; code text; sid uuid; untriaged boolean; given text; rt jsonb;
begin
 perform okb_private.lock_writes();
 a:=okb_private.current_actor();
 select s.code, s.scope_id, i.triage is null into code, sid, untriaged
 from okb_private.new_item i join okb.scope s on s.scope_id=i.scope_id where i.item_id=p_item_id for update of i;
 if code is null or not (code=any(array(select okb_storage.usable_buckets('read'))))
  or not (code=any(array(select okb_storage.usable_buckets('edit')))) then
  return okb_private.log_refusal('okb_save_triage', 'Refused: no new item by that id is in a scope where you may change files', code, null, null);
 end if;
 if not exists (select 1 from okb_private.job j where j.kind='triage' and j.state='claimed' and j.scope_id=sid
   and j.claimed_by=a.actor_id and okb_private.job_claim_holds(j.claimed_at)
   and jsonb_typeof(j.payload->'items')='array' and j.payload->'items' ? p_item_id::text) then
  return okb_private.log_refusal('okb_save_triage',
   'Refused: triage is saved only by the person holding a live claim on a triage job that lists the item', code, null, null);
 end if;
 if not untriaged then
  return okb_private.log_refusal('okb_save_triage', 'Refused: that item''s triage is already saved', code, null, null);
 end if;
 -- The routine is one the person may read: the one triage names, or else the first whose start holds the item.
 if jsonb_typeof(coalesce(p_triage, 'null'))='object' then
  given:=case jsonb_typeof(p_triage->'routine') when 'string' then p_triage->>'routine' when 'object' then p_triage->'routine'->>'record_id' end;
  if given is not null and not exists (select 1 from okb_private.item_routines(true) r where r.record_id::text=lower(btrim(given))) then
   return okb_private.log_refusal('okb_save_triage', 'Refused: no routine by that id is in force in the Routines scope with an on_item start you may read', code, null, null);
  end if;
  if given is null then
   rt:=okb_private.item_routine(p_item_id, true);
   p_triage:=p_triage||jsonb_build_object('routine', rt->'record_id');
  end if;
 end if;
 return okb_private.save_triage(p_item_id, p_triage);
end $$;

-- What waits for the person, as before. An item's triage gives the routine it starts only to a person who may read it.
create or replace function okb.okb_waiting_items(p_limit integer default 20) returns jsonb
language plpgsql stable security definer set search_path=pg_catalog as $$
declare a okb.actor;
begin
 a:=okb_private.read_actor();
 return (with readable as (
   select s.scope_id, s.code, case when a.authority_class='administrator' then '-infinity'::timestamptz
    else coalesce((select min(z.issued_at) from okb.authorisation z where z.executor_actor_id=a.actor_id and z.scope_id=s.scope_id
     and z.mode='standing_permission' and z.record_id is null and not z.own_records and 'read'=any(z.allowed_actions)
     and okb_private.authority_live(z.authorisation_id)), 'infinity'::timestamptz) end as since
   from okb.scope s where s.code in (select okb_storage.usable_buckets('read'))),
  unseen as (
   select n.*, r.code from okb_private.new_item n join readable r on r.scope_id=n.scope_id and n.copied_at>=r.since
   where not n.history and not exists (select 1 from okb_private.item_notice x where x.item_id=n.item_id and x.actor_id=a.actor_id)),
  shown as (
   select u.*, case u.triage->>'class' when 'suspect' then 0 when 'action' then 1 when 'promise' then 1 else 2 end as rank from unseen u
   where u.triage is not null and u.triage->>'class'<>'noise'
   order by rank, coalesce(u.item_date, u.copied_at) desc, u.item_id limit greatest(1, least(coalesce(p_limit, 20), 50))),
  noise as (select u.item_id, u.copied_at from unseen u where u.triage->>'class'='noise'),
  in_session as (
   select distinct e.v from okb_private.job j
   cross join lateral jsonb_array_elements_text(case when jsonb_typeof(j.payload->'items')='array' then j.payload->'items' else '[]'::jsonb end) e(v)
   where j.kind='triage' and j.lane='session' and j.state='waiting' and j.scope_id in (select s.scope_id from okb.scope s where s.code=any(okb_private.embedding_buckets())))
  select jsonb_build_object(
   'items', coalesce((select jsonb_agg(jsonb_build_object('item_id', i.item_id, 'scope', i.code, 'source', i.source, 'object', i.object,
     'key', i.key, 'from', i.label->>'from', 'title', i.label->>'title', 'item_date', coalesce(i.item_date, i.copied_at),
     'attachments', i.attachments, 'triage', case when jsonb_typeof(i.triage->'routine')='object'
      and not okb_private.can_read_record((i.triage->'routine'->>'record_id')::uuid) then i.triage-'routine' else i.triage end, 'suspect', i.suspect) order by i.rank, coalesce(i.item_date, i.copied_at) desc, i.item_id) from shown i), '[]'::jsonb),
   'noise', (select count(*) from noise),
   'noise_ids', coalesce((select jsonb_agg(z.item_id order by z.copied_at desc, z.item_id)
     from (select * from noise order by copied_at desc, item_id limit 200) z), '[]'::jsonb),
   'untriaged', (select count(*) from unseen u where u.triage is null and u.triage_failed_at is null and u.item_id::text in (select v from in_session))));
end $$;

-- The untriaged items of p_item_ids, as a session's triage reads them, as before, each with routine: the routine in force
-- it starts, {record_id, title}, among those the person may read, or null.
create or replace function okb.okb_get_new_items(p_item_ids uuid[]) returns jsonb
language plpgsql stable security definer set search_path=pg_catalog as $$
declare b text[];
begin
 perform okb_private.read_actor();
 b:=array(select okb_storage.usable_buckets('read') intersect select okb_storage.usable_buckets('edit'));
 return jsonb_build_object('items', coalesce((select jsonb_agg(jsonb_build_object('item_id', n.item_id, 'scope', s.code, 'source', n.source,
   'object', n.object, 'key', n.key, 'from', n.label->>'from', 'title', n.label->>'title', 'item_date', coalesce(n.item_date, n.copied_at),
   'sent', n.sent, 'added', coalesce(n.label->'added'='true'::jsonb, false), 'text', n.text, 'attachments', n.attachments, 'suspect', n.suspect,
   'routine', case when not n.sent and n.suspect is null then okb_private.item_routine(n.item_id, true) end)
   order by n.copied_at, n.item_id)
  from okb_private.new_item n join okb.scope s on s.scope_id=n.scope_id
  where n.item_id=any(coalesce(p_item_ids, '{}')) and n.triage is null and not n.history and s.code=any(b)), '[]'::jsonb));
end $$;
notify pgrst, 'reload schema';

insert into okb_private.schema_upgrade(id) values ('0037-routine-starts-on-item') on conflict (id) do nothing;
