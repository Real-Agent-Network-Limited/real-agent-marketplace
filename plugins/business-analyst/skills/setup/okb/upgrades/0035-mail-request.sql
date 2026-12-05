-- 0035-mail-request
-- base: fd91f8a
-- redeploy: okb-mail
-- okb-mail runs a change to a mailbox only when Real Agent's connector signed the request: send, reply, draft_send,
-- draft_edit, delete, signature_set, save_attachment, set_up and watch. okb_private.mail_request keeps each signed
-- request by the person's actor and the time it was signed, so okb-mail runs each one once. A row is deleted an hour
-- on. okb-mail refuses every signed action while this table is missing. The same text is in setup.sql. Safe to run
-- twice. Run as the postgres login.

-- ===================================================================
-- 8as. Each mailbox change Real Agent's connector signed, used once. Upgrade 0035-mail-request.
-- ===================================================================

set role okb_owner;
-- Each request Real Agent's connector signed for okb-mail's send, reply, draft_send, draft_edit, delete,
-- signature_set, save_attachment, set_up or watch, by the person's actor and the time it was signed, so okb-mail runs each one once. A
-- row is deleted an hour on, as okb-mail refuses a request signed more than 60 seconds before it reaches it.
create table if not exists okb_private.mail_request (
 actor_id uuid not null references okb.actor(actor_id),
 signed_at timestamptz not null,
 used_at timestamptz not null default clock_timestamp(),
 primary key (actor_id, signed_at)
);
create index if not exists mail_request_signed_idx on okb_private.mail_request(signed_at);
alter table okb_private.mail_request enable row level security;
revoke all on okb_private.mail_request from public, anon, authenticated, service_role;
grant select, insert, delete on okb_private.mail_request to okb_writer;
drop policy if exists mail_request_writer_all on okb_private.mail_request;
create policy mail_request_writer_all on okb_private.mail_request for all to okb_writer using (true) with check (true);
reset role;

insert into okb_private.schema_upgrade(id) values ('0035-mail-request') on conflict (id) do nothing;
