-- 0008-claim-index-and-worker-wait: file search upgrade
-- base: c039c67
-- redeploy: file-search-worker
-- A computer's claim of waiting parts walks a new index of them in its own order, chunk_claim for chunks and
-- sentence_claim for sentences, and stops at its limit, in place of reading every waiting part and sorting them. Each
-- claim checks a part's file version and bucket as it goes. And file-search-worker makes vectors again, for the chunks
-- and sentences no computer made in time: a chunk once its file's text was taken longer than worker_wait() ago, a
-- sentence once its chunk's vector was made longer than that ago. worker_settings.worker_wait sets the wait, an hour
-- unless changed. The worker leaves a part a computer holds under its 10-minute claim. dispatch asks for an embed run
-- while such a part waits. Entities' vectors are made on the computers alone. Safe to run twice. Run as postgres.
-- Building the indexes blocks writes to file_search.chunk and file_search.chunk_sentence while they build.

create index if not exists chunk_claim on file_search.chunk(chunk_id) where state='waiting' and attempts<5;
create index if not exists sentence_claim on file_search.chunk_sentence(chunk_id, ordinal) where state='waiting' and attempts<5;

-- How long a chunk or sentence waits for a computer before the worker's embed job takes it.
create table if not exists file_search.worker_settings (
 only_row boolean primary key default true check (only_row),
 worker_wait interval not null default interval '1 hour' check (worker_wait>=interval '0')
);
insert into file_search.worker_settings default values on conflict (only_row) do nothing;
revoke all on file_search.worker_settings from public, anon, authenticated;
create or replace function file_search.worker_wait() returns interval
language sql stable set search_path=pg_catalog as $$
 select coalesce((select s.worker_wait from file_search.worker_settings s), interval '1 hour')
$$;
revoke all on function file_search.worker_wait() from public, anon, authenticated;

-- The chunks and sentences the worker's embed job may take now: waiting past the wait, not tried in the last five
-- minutes, and held by no computer's claim of the last 10 minutes. has_work('embed') reads these.
create or replace view file_search.claimable_chunk with (security_invoker=true) as
 select w.* from file_search.chunk w join file_search.file_version v on v.version_id=w.version_id
 where w.state='waiting' and v.state not in ('retired','purged') and w.attempts<5
  and (w.last_attempt_at is null or w.last_attempt_at<clock_timestamp()-interval '5 minutes')
  and (w.claimed_at is null or w.claimed_at<clock_timestamp()-interval '10 minutes')
  and coalesce(v.finished_at, '-infinity')<clock_timestamp()-file_search.worker_wait();
create or replace view file_search.claimable_sentence with (security_invoker=true) as
 select w.* from file_search.chunk_sentence w join file_search.chunk c on c.chunk_id=w.chunk_id
 join file_search.file_version v on v.version_id=c.version_id
 where w.state='waiting' and c.state='embedded' and v.state not in ('retired','purged') and w.attempts<5
  and (w.last_attempt_at is null or w.last_attempt_at<clock_timestamp()-interval '5 minutes')
  and (w.claimed_at is null or w.claimed_at<clock_timestamp()-interval '10 minutes')
  and coalesce(c.embedded_at, '-infinity')<clock_timestamp()-file_search.worker_wait();
revoke all on file_search.claimable_chunk, file_search.claimable_sentence from public, anon, authenticated;

-- The worker's chunk claim walks chunk_claim and checks each chunk's version as it goes.
create or replace function file_search.claim_chunks(p_limit integer, p_call bigint default null)
returns table(chunk_id uuid, body text)
language sql volatile set search_path=pg_catalog as $$
 with picked as materialized (
  select w.chunk_id from file_search.chunk w
  where w.state='waiting' and w.attempts<5
   and (w.last_attempt_at is null or w.last_attempt_at<clock_timestamp()-interval '5 minutes')
   and (w.claimed_at is null or w.claimed_at<clock_timestamp()-interval '10 minutes')
   and exists (select 1 from file_search.file_version v
    where v.version_id=w.version_id and v.state not in ('retired','purged')
     and coalesce(v.finished_at, '-infinity')<clock_timestamp()-file_search.worker_wait())
  order by w.chunk_id limit greatest(1, least(p_limit, 50)) for update of w skip locked),
 claimed as (
  update file_search.chunk c set attempts=c.attempts+1, last_attempt_at=clock_timestamp()
  from picked p where c.chunk_id=p.chunk_id
  returning c.chunk_id, c.version_id, c.object_id, c.body),
 noted as (
  insert into file_search.worker_claim(call_id, version_id, chunk_id, object_id)
  select p_call, c.version_id, c.chunk_id, c.object_id from claimed c where p_call is not null)
 select c.chunk_id, c.body from claimed c
$$;

-- The worker's sentence claim, as 0005-worker-budget made it, taking a sentence once its chunk's vector has waited.
create or replace function file_search.claim_sentences(p_limit integer, p_chars integer)
returns table(sentence_id uuid, body text)
language sql volatile set search_path=pg_catalog as $$
 with locked as materialized (
  select w.sentence_id, w.body, w.last_attempt_at, w.chunk_id, w.ordinal
  from file_search.chunk_sentence w join file_search.chunk c on c.chunk_id=w.chunk_id
  where w.state='waiting' and c.state='embedded' and w.attempts<5
   and (w.last_attempt_at is null or w.last_attempt_at<clock_timestamp()-interval '5 minutes')
   and (w.claimed_at is null or w.claimed_at<clock_timestamp()-interval '10 minutes')
   and coalesce(c.embedded_at, '-infinity')<clock_timestamp()-file_search.worker_wait()
  order by w.last_attempt_at nulls first, w.chunk_id, w.ordinal limit greatest(1, least(p_limit, 50))
  for update of w skip locked),
 picked as materialized (
  select l.sentence_id from (select l.sentence_id, row_number() over k as n, sum(length(l.body)) over k as total
   from locked l
   window k as (order by l.last_attempt_at nulls first, l.chunk_id, l.ordinal rows between unbounded preceding and current row)) l
  where l.n=1 or l.total<=p_chars)
 update file_search.chunk_sentence s set attempts=s.attempts+1, last_attempt_at=clock_timestamp()
 from picked p where s.sentence_id=p.sentence_id
 returning s.sentence_id, s.body
$$;

-- Called every minute by the schedule schedule.sql sets up. Records the worker's answers, fails exhausted rows, then
-- asks the worker to take text while a file waits, and to make vectors while a chunk or sentence has waited past
-- worker_wait() for a computer, each while no run of that job is already at work. net and vault are Supabase's own, so
-- this runs only once schedule.sql has run.
create or replace function file_search.dispatch() returns integer
language plpgsql volatile set search_path=pg_catalog as $$
declare address text; secret text; calls integer:=0;
begin
 perform file_search.record_worker_answers();
 perform file_search.expire_exhausted();
 select decrypted_secret into address from vault.decrypted_secrets where name='file_search_project_url';
 select decrypted_secret into secret from vault.decrypted_secrets where name='file_search_worker_secret';
 if address is null or secret is null then raise exception 'Run schedule.sql first: the project address or worker secret is missing from Vault' using errcode='55000'; end if;
 if file_search.has_work('extract') and not file_search.job_running('extract') then
  perform file_search.call_worker('extract');
  calls:=calls+1;
 end if;
 if file_search.has_work('embed') and not file_search.job_running('embed') then
  perform file_search.call_worker('embed');
  calls:=calls+1;
 end if;
 return calls;
end $$;

-- Whether a file is in one of the buckets. A function of its own, with its own search_path, so it is never inlined: a
-- claim's planner then walks chunk_claim or sentence_claim in order and checks each part's bucket as it goes, instead of
-- reading every waiting part of a small bucket and sorting them.
create or replace function file_search.object_in_buckets(p_object uuid, p_buckets text[]) returns boolean
language sql stable set search_path=pg_catalog as $$
 select exists(select 1 from storage.objects o where o.id=p_object and o.bucket_id=any(p_buckets))
$$;
revoke all on function file_search.object_in_buckets(uuid,text[]) from public, anon, authenticated;

-- A computer's claim, as 0007-embed-on-the-device made it, with each pick walking chunk_claim or sentence_claim in
-- its order and checking the part's version and bucket as it goes, so it reads only the parts it takes and those it
-- passes over. A part the worker tried in the last five minutes may still be claimed: whichever vector is recorded
-- first is kept.
create or replace function file_search.claim_for_device(p_claimant uuid, p_buckets text[], p_limit integer, p_object uuid default null)
returns table(kind text, id uuid, body text)
language plpgsql volatile set search_path=pg_catalog as $$
declare n integer:=greatest(0, least(coalesce(p_limit, 50), 50)); got integer;
begin
 if p_claimant is null then raise exception 'A claim names who claims it' using errcode='22023'; end if;
 if n=0 or coalesce(cardinality(p_buckets), 0)=0 then return; end if;
 return query
 with picked as materialized (
  select w.chunk_id from file_search.chunk w
  where w.state='waiting' and w.attempts<5
   and (w.claimed_at is null or w.claimed_at<clock_timestamp()-interval '10 minutes')
   and (p_object is null or w.object_id=p_object)
   and exists (select 1 from file_search.file_version v where v.version_id=w.version_id and v.state not in ('retired','purged'))
   and file_search.object_in_buckets(w.object_id, p_buckets)
  order by w.chunk_id limit n for update of w skip locked),
 claimed as (
  update file_search.chunk c set attempts=c.attempts+1, last_attempt_at=clock_timestamp(), claimed_by=p_claimant, claimed_at=clock_timestamp()
  from picked p where c.chunk_id=p.chunk_id
  returning c.chunk_id, c.body)
 select 'chunk'::text, c.chunk_id, c.body from claimed c;
 get diagnostics got=row_count;
 n:=n-got;
 if n=0 then return; end if;
 return query
 with picked as materialized (
  select w.sentence_id from file_search.chunk_sentence w
  where w.state='waiting' and w.attempts<5
   and (w.claimed_at is null or w.claimed_at<clock_timestamp()-interval '10 minutes')
   and (p_object is null or w.object_id=p_object)
   and exists (select 1 from file_search.chunk c where c.chunk_id=w.chunk_id and c.state='embedded')
   and file_search.object_in_buckets(w.object_id, p_buckets)
  order by w.chunk_id, w.ordinal limit n for update of w skip locked),
 claimed as (
  update file_search.chunk_sentence s set attempts=s.attempts+1, last_attempt_at=clock_timestamp(), claimed_by=p_claimant, claimed_at=clock_timestamp()
  from picked p where s.sentence_id=p.sentence_id
  returning s.sentence_id, s.body)
 select 'sentence'::text, c.sentence_id, c.body from claimed c;
 get diagnostics got=row_count;
 n:=n-got;
 if n=0 or p_object is not null then return; end if;
 -- An entity's vector is made from its name and type alone, as a search compares them.
 return query
 with picked as materialized (
  select w.entity_id from file_search.entity w
  where w.state='waiting' and w.attempts<5
   and (w.claimed_at is null or w.claimed_at<clock_timestamp()-interval '10 minutes')
   and file_search.entity_claimable(w.entity_id, p_buckets)
  order by w.created_at, w.entity_id limit n for update of w skip locked),
 claimed as (
  update file_search.entity e set attempts=e.attempts+1, last_attempt_at=clock_timestamp(), claimed_by=p_claimant, claimed_at=clock_timestamp()
  from picked p where e.entity_id=p.entity_id
  returning e.entity_id, e.name, e.entity_type)
 select 'entity'::text, c.entity_id, c.name||' ('||c.entity_type||')' from claimed c;
end $$;
revoke all on function file_search.claim_chunks(integer,bigint), file_search.claim_sentences(integer,integer),
 file_search.dispatch(), file_search.claim_for_device(uuid,text[],integer,uuid) from public, anon, authenticated;

insert into file_search.schema_upgrade(id) values ('0008-claim-index-and-worker-wait') on conflict (id) do nothing;
