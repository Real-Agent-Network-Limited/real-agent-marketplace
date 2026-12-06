-- 0038-routine-sender-match
-- base: 7fb24a17
-- A routine's start matches its from_domains against the sender's one whole address, and an item found suspect
-- starts no routine. The same text is in setup.sql. Safe to run twice. Run as the postgres login.

-- ===================================================================
-- 8av. A routine's sender match takes one whole address. Upgrade 0038-routine-sender-match.
-- ===================================================================

-- Whether a start's on_item holds an item, as before, with the sender read as one whole address. With a < in p_from, the
-- address is the text inside the angle brackets that end it; without one, it is the whole of p_from. It holds exactly
-- one @, and no space, quote, angle bracket, comma, semicolon, colon or bracket. Any other p_from has no domain, and no
-- from_domains list holds it. Nor does a p_from of 200 characters or more: the intake keeps 200, so its end may be cut.
create or replace function okb_private.on_item_holds(p_on jsonb, p_source text, p_object text, p_file boolean, p_from text,
 p_title text, p_text text) returns boolean
language plpgsql immutable set search_path=pg_catalog as $$
declare kind text; f text:=btrim(coalesce(p_from, '')); addr text; dom text; lists jsonb:='{}'::jsonb; k text; v text[];
begin
 if jsonb_typeof(p_on) is distinct from 'object' then return false; end if;
 kind:=case when p_file then 'file'
  when p_object='messages' and p_source ~ '(^|_)(g?mail|email|outlook|inbox)(_|$)' then 'mail'
  when p_object='events' and p_source ~ '(^|_)calendar(_|$)' then 'calendar' else 'other' end;
 if coalesce(p_on->>'source', 'any') not in ('any', kind) then return false; end if;
 addr:=lower(btrim(coalesce(case when strpos(f, '<')>0 then substring(f from '<([^<>]*)>\s*$') else f end, '')));
 if length(f)>=200 or addr !~ '^[^@\s<>"'',;:()\[\]]+@[^@\s<>"'',;:()\[\]]+$' then addr:=''; end if;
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

-- The routine a new item starts, as before: null too for an item the intake found suspect, and for one triage saved as
-- suspect.
create or replace function okb_private.item_routine(p_item_id uuid, p_reader boolean) returns jsonb
language sql stable security definer set search_path=pg_catalog as $$
 select jsonb_build_object('record_id', r.record_id, 'title', r.title)
 from okb_private.new_item i cross join okb_private.item_routines(p_reader) r
 where i.item_id=p_item_id and not i.sent
  and coalesce(jsonb_array_length(case when jsonb_typeof(i.suspect)='array' then i.suspect end), 0)=0
  and coalesce(i.triage->>'class', '')<>'suspect'
  and okb_private.on_item_holds(r.on_item, i.source, i.object, i.object_id is not null, i.label->>'from', i.label->>'title', i.text)
 order by lower(r.title), r.record_id limit 1
$$;
revoke all on function okb_private.on_item_holds(jsonb,text,text,boolean,text,text,text), okb_private.item_routine(uuid,boolean)
 from public, anon, authenticated;

insert into okb_private.schema_upgrade(id) values ('0038-routine-sender-match') on conflict (id) do nothing;
