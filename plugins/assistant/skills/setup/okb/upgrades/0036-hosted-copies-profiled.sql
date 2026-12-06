-- 0036-hosted-copies-profiled
-- base: a16c2d3
-- redeploy: source-watch, source-pull
-- Data mapper reads the copies Real Agent makes itself. okb_private.queue_profile queues a profile job, on a person's
-- computer, for each object source-watch or source-pull copies: a mailbox's messages, a calendar feed's events and each
-- hosted pull's object. An object that already waits, or whose profile ended in the last day, is not queued again. The same
-- text is in setup.sql. Safe to run twice. Run as the postgres login.

-- ===================================================================
-- 8at. Data mapper reads the copies Real Agent makes itself. Upgrade 0036-hosted-copies-profiled.
-- ===================================================================

-- Queues a profile job, on a person's computer, for an object a hosted function copied: source-watch's mailboxes and
-- calendar feeds, and source-pull's hosted pulls. Profile jobs alone, in the source's own scope, with the dedupe key
-- okb_add_source_job gives, so an object that already waits is not queued twice. An object whose profile ended in the
-- last day, done or failed, is not queued again, since a mailbox is copied every 5 minutes. Returns the waiting job's id,
-- or null when none waits.
create index if not exists job_profile_ended on okb_private.job(dedupe_key, finished_at)
 where kind='profile' and state in ('done','failed') and dedupe_key is not null;

create or replace function okb_private.queue_profile(p_scope text, p_source text, p_object text) returns uuid
language plpgsql volatile security definer set search_path=pg_catalog as $$
declare src text:=lower(btrim(coalesce(p_source,''))); obj text:=btrim(coalesce(p_object,'')); dedupe text;
begin
 if src='' or obj='' then raise exception 'A profile job names its source and object' using errcode='22023'; end if;
 dedupe:='profile:'||src||':'||obj;
 if exists (select 1 from okb_private.job j where j.kind='profile' and j.dedupe_key=dedupe and j.state in ('done','failed') and j.finished_at>clock_timestamp()-interval '1 day') then
  return null;
 end if;
 return okb_private.enqueue_job('device', 'profile', p_scope, jsonb_build_object('source', src, 'object', obj), 6, dedupe);
end $$;
revoke all on function okb_private.queue_profile(text,text,text) from public, anon, authenticated;

insert into okb_private.schema_upgrade(id) values ('0036-hosted-copies-profiled') on conflict (id) do nothing;
