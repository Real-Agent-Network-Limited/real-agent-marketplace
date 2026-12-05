-- 0032-fetched-rows-win
-- base: cd060e6
-- redeploy: source-pull, source-watch
-- A row the intake fetched from the system itself wins over one a person gave. okb_private.new_item gains fetched,
-- true for a row source-watch or source-pull fetched. okb_private.note_new_items takes it as p_fetched, and a fetched
-- row replaces a given row with the same key: its text, attachments and suspect reasons are the fetched row's, it is
-- triaged again, and each person is shown it again. Every other repeat is left as it is. A replaced row takes a new
-- id, so a triage of the given row still under way saves nothing on it. okb_note_new_items no longer takes items, and
-- refuses a calendar feed's source, which Real Agent copies itself. The same text is in setup.sql. Safe to run twice.
-- Run as the postgres login.

alter table okb_private.new_item add column if not exists fetched boolean not null default false;

drop function if exists okb_private.note_new_items(text,text,text,jsonb,boolean);
create or replace function okb_private.note_new_items(p_scope text, p_source text, p_object text, p_items jsonb, p_history boolean,
 p_fetched boolean default false)
returns jsonb language plpgsql volatile security definer set search_path=pg_catalog as $$
declare sid uuid; noted integer; old integer; ready uuid[]; replaced uuid[]; job uuid;
begin
 select s.scope_id into sid from okb.scope s where s.code=p_scope;
 if sid is null then raise exception 'No scope has the code %', p_scope using errcode='22023'; end if;
 if coalesce(btrim(p_source), '')='' or coalesce(btrim(p_object), '')='' then
  raise exception 'New items name their source and object' using errcode='22023'; end if;
 if jsonb_typeof(coalesce(p_items, 'null'))<>'array' then raise exception 'New items are a list' using errcode='22023'; end if;
 if exists (select 1 from jsonb_array_elements(p_items) x where jsonb_typeof(x)<>'object' or coalesce(btrim(x->>'key'), '')=''
   or (x ? 'attachments' and jsonb_typeof(x->'attachments') not in ('array','null'))) then
  raise exception 'Each new item names its key, and its attachments are a list' using errcode='22023'; end if;
 if jsonb_array_length(p_items)>500 then raise exception 'New items are at most 500 a call' using errcode='22023'; end if;
 if exists (select 1 from jsonb_array_elements(p_items) x where octet_length(x->>'text')>102400) then
  raise exception 'A new item''s text is 100 KB at most' using errcode='22023'; end if;
 -- A given row a fetched one replaces takes a new id, so a triage of the given row still under way saves nothing on
 -- it, and each person who was shown the given row is shown the fetched one.
 if coalesce(p_fetched, false) then
  delete from okb_private.item_notice n using okb_private.new_item i
  where n.item_id=i.item_id and i.scope_id=sid and i.source=lower(btrim(p_source)) and i.object=btrim(p_object) and i.object_id is null
   and not i.fetched and i.key in (select x->>'key' from jsonb_array_elements(p_items) x);
 end if;
 with given as (
  select distinct on (x->>'key') x->>'key' as key, (x->>'date')::timestamptz as item_date, x->>'text' as text,
   jsonb_strip_nulls(jsonb_build_object('from', okb_private.item_line(x->>'from', 200), 'title', okb_private.item_line(x->>'title', 200))) as label,
   coalesce(nullif(x->'attachments', 'null'::jsonb), '[]'::jsonb) as attachments, coalesce(x->'sent'='true'::jsonb, false) as sent,
   (select jsonb_agg(jsonb_build_object('check', left(e->>'check', 40), 'why', okb_private.item_line(e->>'why', 240)) order by r.at)
    from jsonb_array_elements(case when jsonb_typeof(x->'suspect')='array' then x->'suspect' else '[]'::jsonb end) with ordinality r(e, at)
    where jsonb_typeof(e)='object') as suspect,
   coalesce(x->'spam'='true'::jsonb, false) as spam
  from jsonb_array_elements(p_items) x),
 checked as (
  select g.key, g.item_date, g.text, g.label, g.sent, g.suspect, g.spam,
   coalesce((select jsonb_agg(case when jsonb_typeof(e)='object' and e ? 'path' and exists (select 1 from file_search.file_version v
      where v.bucket_id=p_scope and v.name=e->>'path' and v.state in ('extracted','no_text','unsupported','failed'))
     then e-'read'-'skipped'||'{"read": true}'::jsonb when jsonb_typeof(e)='object' and e ? 'path' then e-'read'-'skipped'
     when jsonb_typeof(e)='object' then e-'read' else e end order by a.at)
    from jsonb_array_elements(g.attachments) with ordinality a(e, at)), '[]'::jsonb) as attachments
  from given g),
 marked as (
  select c.*, (select count(*) from jsonb_array_elements(c.attachments) e where jsonb_typeof(e)='object' and e ? 'path'
    and not coalesce(e->'read'='true'::jsonb, false))::integer as waiting_on,
   coalesce(p_history, false) or coalesce(c.item_date<now()-interval '7 days', false) as history from checked c),
 added as (
  insert into okb_private.new_item(scope_id, source, object, key, item_date, label, text, attachments, history, sent, waiting_on, released_at,
   suspect, triage, fetched)
  select sid, lower(btrim(p_source)), btrim(p_object), m.key, m.item_date, m.label, case when not m.history and not m.spam then m.text end, m.attachments,
   m.history, m.sent, m.waiting_on, case when m.waiting_on=0 or m.spam then now() end, m.suspect,
   case when m.spam then jsonb_build_object('class', 'noise', 'summary', 'The system it came from marked it as spam.', 'why', null, 'due', null,
    'related', '[]'::jsonb, 'triaged_at', now(), 'by', 'server') end, coalesce(p_fetched, false)
  from marked m
  on conflict (scope_id, source, object, key) where object_id is null do update set
   item_id=gen_random_uuid(), item_date=excluded.item_date, copied_at=now(), label=excluded.label, text=excluded.text, attachments=excluded.attachments,
   history=excluded.history, sent=excluded.sent, waiting_on=excluded.waiting_on, released_at=excluded.released_at,
   suspect=excluded.suspect, triage=excluded.triage, triage_failed_at=null, fetched=true
  where not new_item.fetched and excluded.fetched
  returning item_id, history, released_at, triage, xmax<>0 as replaced)
 select count(*) filter (where not a.replaced), count(*) filter (where a.history and not a.replaced),
  coalesce(array_agg(a.item_id order by a.item_id) filter (where not a.history and a.released_at is not null and a.triage is null), '{}'),
  coalesce(array_agg(a.item_id order by a.item_id) filter (where a.replaced), '{}')
 into noted, old, ready, replaced from added a;
 job:=okb_private.queue_triage(sid, ready);
 return jsonb_build_object('noted', noted, 'history', old, 'replaced', cardinality(replaced), 'queued', cardinality(ready), 'job_id', job);
end $$;
revoke all on function okb_private.note_new_items(text,text,text,jsonb,boolean,boolean) from public, anon, authenticated;

create or replace function okb.okb_note_new_items(p_source text, p_object text, p_items jsonb, p_history boolean default false)
returns jsonb language plpgsql volatile security definer set search_path=pg_catalog as $$
declare s jsonb;
begin
 perform okb_private.lock_writes();
 perform okb_private.current_actor();
 s:=okb_private.source_of(p_source);
 if s is null or not ((s->>'scope')=any(array(select okb_storage.usable_buckets('read'))))
  or not ((s->>'scope')=any(array(select okb_storage.usable_buckets('edit')))) then
  return okb_private.log_refusal('okb_note_new_items', 'Refused: no source by that name is in a scope where you may change files', s->>'scope', 'model', null);
 end if;
 if exists (select 1 from okb_private.calendar_feed f where f.source=s->>'source') then
  return okb_private.log_refusal('okb_note_new_items', 'Refused: Real Agent copies this source itself', s->>'scope', 'model', null);
 end if;
 if jsonb_typeof(coalesce(p_items, '[]'::jsonb))<>'array' or jsonb_array_length(coalesce(p_items, '[]'::jsonb))>0 then
  return okb_private.log_refusal('okb_note_new_items', 'Refused: new items come from a source''s copy', s->>'scope', 'model', null);
 end if;
 return okb_private.note_new_items(s->>'scope', s->>'source', p_object, '[]'::jsonb, p_history);
end $$;

notify pgrst, 'reload schema';

insert into okb_private.schema_upgrade(id) values ('0032-fetched-rows-win') on conflict (id) do nothing;
