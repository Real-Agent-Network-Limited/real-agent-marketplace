-- 0033-mailbox
-- base: b690c91
-- redeploy: okb-mail, source-watch
-- A firm's mailboxes, read, drafted and sent from by the okb-mail hosted function, and kept current by source-watch.
-- okb_private.mailbox holds where each mailbox is, who signs in to it, its From address, its SMTP host and port, its
-- plain-text and HTML signatures, and whether source-watch keeps it current. The password is never kept here: okb-mail
-- saves it in the Vault, as the secret imap_<name>, once okb_save_mailbox has accepted the caller. okb_save_mailbox,
-- okb_save_mailbox_signature, okb_list_mailboxes and okb_set_mailbox_watch are an administrator's alone, and a refusal
-- is logged. A mailbox kept current is checked every 5 minutes by source-watch, which copies its inbox's and Sent
-- folder's new messages, as rows, to the source mail_<mailbox>, and keeps where each folder's check got to in
-- okb_private.mailbox_watch, and the domains its Sent folder wrote to in okb_private.mail_known_domain. okb_list_watched
-- lists the mailboxes beside the calendar feeds and alerts, and okb_note_new_items refuses a mailbox's source, which Real
-- Agent copies itself. The schedule calls source-watch's mail mode only while a mailbox is kept current. The same text
-- is in setup.sql and schedule.sql. Safe to run twice. Run as the postgres login.

-- ===================================================================
-- 8ar. Mailboxes, read, drafted, sent from and kept current. Upgrade 0033-mailbox.
-- ===================================================================

-- Where each mailbox is and who signs in to it, one row per mailbox: its IMAP host and port, its username, its From
-- address, its SMTP host and port, for a mailbox that sends, its signatures, and whether source-watch keeps it current.
-- The password is not here: it is saved in the Vault as the secret imap_<name>, by okb-mail, once okb_list_mailboxes or
-- okb_save_mailbox has accepted the caller as an administrator. Only the functions below read or change a row.
create table if not exists okb_private.mailbox (
 name text primary key check (name ~ '^[a-z0-9][a-z0-9_]{0,39}$'),
 host text not null,
 port int not null default 993 check (port between 1 and 65535),
 username text not null,
 updated_at timestamptz not null default now(),
 address text check (address is null or (length(address)<=320 and address ~ '^[^@\s<>,;"]+@[^@\s<>,;"]+\.[^@\s<>,;"]+$')),
 smtp_host text,
 smtp_port int not null default 465 check (smtp_port between 1 and 65535),
 signature text,
 signature_html text check (signature_html is null or length(signature_html)<=50000),
 watch boolean not null default false
);
revoke all on okb_private.mailbox from public, anon, authenticated;

-- Where source-watch's last check of a mailbox got to, for the inbox and for the folder the server marks \Sent: each
-- folder's UIDVALIDITY and UIDNEXT, and, while a folder's first copy, or its copy after a new UIDVALIDITY, still has
-- messages to take, the UIDNEXT that copy began at, below which each message is history. Then when it checked and
-- copied, how many messages it has copied, what went wrong, never a password, and since when a check holds it, so two
-- checks never copy the same messages.
create table if not exists okb_private.mailbox_watch (
 name text primary key references okb_private.mailbox(name) on delete cascade on update cascade,
 uidvalidity text check (length(uidvalidity)<=40),
 uidnext bigint check (uidnext>=0),
 history_until bigint check (history_until>=0),
 sent_uidvalidity text check (length(sent_uidvalidity)<=40),
 sent_uidnext bigint check (sent_uidnext>=0),
 sent_history_until bigint check (sent_history_until>=0),
 last_checked timestamptz,
 last_copy timestamptz,
 copied bigint not null default 0,
 last_error text check (length(last_error)<=500),
 running_since timestamptz
);
revoke all on okb_private.mailbox_watch from public, anon, authenticated;

-- The domains the person has written to from each mailbox, as its Sent folder's copies give them. A mailbox's check
-- reads them to find an inbox email suspect: a Reply-To on a domain written to is not suspect, and a From domain that
-- looks like one written to, without being it, is.
create table if not exists okb_private.mail_known_domain (
 mailbox text not null references okb_private.mailbox(name) on delete cascade,
 domain text not null check (length(domain) between 1 and 253),
 first_seen timestamptz not null default now(),
 primary key (mailbox, domain)
);
revoke all on okb_private.mail_known_domain from public, anon, authenticated;

-- Saves a mailbox's settings: adds it, or changes the one that has the name. Only an administrator saves one. The name is
-- lowercase letters, digits, _ and -, at most 40, and starts with a letter or digit. The From address is one email
-- address, the username when none is given. A mailbox with an SMTP host sends as well as drafts: ports 587, 25 and
-- 2525 use STARTTLS and any other port implicit TLS. The signature is plain text, at most 2,000 characters, put under
-- the body of each draft and message. Answers the saved row, never a password.
create or replace function okb_private.save_mailbox(p_name text, p_host text, p_port int, p_username text, p_address text default null,
 p_smtp_host text default null, p_smtp_port int default 465, p_signature text default null) returns jsonb
language plpgsql security definer set search_path=pg_catalog set "TimeZone" to 'UTC' as $$
declare a okb.actor; n text:=lower(btrim(coalesce(p_name,''))); h text:=lower(btrim(coalesce(p_host,''))); u text:=btrim(coalesce(p_username,''));
 e text:=nullif(btrim(coalesce(p_address,'')),''); sh text:=nullif(lower(btrim(coalesce(p_smtp_host,''))),'');
 sig text:=nullif(btrim(coalesce(p_signature,''),E' \n\r\t'),'');
 dns constant text:='^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)*$'; m okb_private.mailbox;
begin
 perform okb_private.lock_writes(); a:=okb_private.current_actor();
 if a.actor_kind<>'human' or a.authority_class<>'administrator' then raise exception 'Only an administrator saves a mailbox' using errcode='42501'; end if;
 if n !~ '^[a-z0-9][a-z0-9_]{0,39}$' then
  raise exception 'A mailbox name is lowercase letters, digits, _ and -, at most 40, starting with a letter or digit, as p_name' using errcode='22023';
 end if;
 if length(h)>253 or h !~ dns then raise exception 'Give the mailbox''s host as a DNS name: letters, digits and inner hyphens in dot-separated labels of at most 63, at most 253 in all, as p_host' using errcode='22023'; end if;
 if p_port is null or p_port<1 or p_port>65535 then raise exception 'The port is from 1 to 65535, as p_port' using errcode='22023'; end if;
 if u='' or length(u)>320 or u ~ '[[:cntrl:]]' then raise exception 'Give the username, at most 320 characters and no control characters, as p_username' using errcode='22023'; end if;
 e:=coalesce(e,u);
 if length(e)>320 or e !~ '^[^@\s<>,;"]+@[^@\s<>,;"]+\.[^@\s<>,;"]+$' then
  raise exception 'Give the From address as one email address, such as ann@example.com, as p_address' using errcode='22023';
 end if;
 if sh is not null and (length(sh)>253 or sh !~ dns) then
  raise exception 'Give the SMTP host as a DNS name, as p_smtp_host, or none for a mailbox that only drafts' using errcode='22023';
 end if;
 if p_smtp_port is null or p_smtp_port<1 or p_smtp_port>65535 then raise exception 'The SMTP port is from 1 to 65535, as p_smtp_port' using errcode='22023'; end if;
 if length(sig)>2000 then raise exception 'The signature is at most 2,000 characters, as p_signature' using errcode='22023'; end if;
 insert into okb_private.mailbox(name,host,port,username,updated_at,address,smtp_host,smtp_port,signature)
 values(n,h,p_port,u,clock_timestamp(),e,sh,p_smtp_port,sig)
 on conflict (name) do update set host=excluded.host, port=excluded.port, username=excluded.username, updated_at=excluded.updated_at,
  address=excluded.address, smtp_host=excluded.smtp_host, smtp_port=excluded.smtp_port, signature=excluded.signature
 returning * into m;
 return jsonb_build_object('name',m.name,'host',m.host,'port',m.port,'username',m.username,'address',m.address,'smtp_host',m.smtp_host,
  'smtp_port',m.smtp_port,'signature',m.signature,'updated_at',m.updated_at);
end $$;

-- The same, for a person signed in: a refusal for a person who is not an administrator is logged, as the second
-- factor's is.
create or replace function okb.okb_save_mailbox(p_name text, p_host text, p_port int, p_username text, p_address text default null,
 p_smtp_host text default null, p_smtp_port int default 465, p_signature text default null) returns jsonb
language plpgsql security definer set search_path=pg_catalog set "TimeZone" to 'UTC' as $$
declare m text; c text;
begin
 return okb_private.save_mailbox(p_name,p_host,p_port,p_username,p_address,p_smtp_host,p_smtp_port,p_signature);
exception when insufficient_privilege then
 get stacked diagnostics m=message_text, c=pg_exception_context;
 if split_part(c,E'\n',1) not like '%at RAISE' then raise; end if;
 return okb_private.log_refusal('okb_save_mailbox',m,null,null,null);
end $$;

-- Sets a mailbox's plain-text signature, its HTML signature or both, for an administrator. A part given as null is kept,
-- and a part given as an empty string, or as spaces alone, is removed. The plain-text signature is at most 2,000
-- characters and the HTML one at most 50,000. Answers the mailbox's name and both signatures as they are now stored.
create or replace function okb_private.save_mailbox_signature(p_name text, p_text text default null, p_html text default null) returns jsonb
language plpgsql security definer set search_path=pg_catalog set "TimeZone" to 'UTC' as $$
declare a okb.actor; n text:=lower(btrim(coalesce(p_name,'')));
 t text:=btrim(p_text,E' \n\r\t'); h text:=btrim(p_html,E' \n\r\t'); m okb_private.mailbox;
begin
 perform okb_private.lock_writes(); a:=okb_private.current_actor();
 if a.actor_kind<>'human' or a.authority_class<>'administrator' then raise exception 'Only an administrator sets a mailbox''s signature' using errcode='42501'; end if;
 if p_text is null and p_html is null then raise exception 'Give the plain-text signature as p_text, the HTML signature as p_html, or both' using errcode='22023'; end if;
 if length(t)>2000 then raise exception 'The signature is at most 2,000 characters, as p_text' using errcode='22023'; end if;
 if length(h)>50000 then raise exception 'The HTML signature is at most 50,000 characters, as p_html' using errcode='22023'; end if;
 update okb_private.mailbox set
  signature=case when p_text is null then signature else nullif(t,'') end,
  signature_html=case when p_html is null then signature_html else nullif(h,'') end,
  updated_at=clock_timestamp()
 where name=n returning * into m;
 if m.name is null then raise exception 'No mailbox is named "%"', n using errcode='22023'; end if;
 return jsonb_build_object('name',m.name,'signature',m.signature,'signature_html',m.signature_html,'updated_at',m.updated_at);
end $$;

create or replace function okb.okb_save_mailbox_signature(p_name text, p_text text default null, p_html text default null) returns jsonb
language plpgsql security definer set search_path=pg_catalog set "TimeZone" to 'UTC' as $$
declare m text; c text;
begin
 return okb_private.save_mailbox_signature(p_name,p_text,p_html);
exception when insufficient_privilege then
 get stacked diagnostics m=message_text, c=pg_exception_context;
 if split_part(c,E'\n',1) not like '%at RAISE' then raise; end if;
 return okb_private.log_refusal('okb_save_mailbox_signature',m,null,null,null);
end $$;

-- Every mailbox's settings, whether it is kept current, and its time of saving, by name, for an administrator. Never a
-- password.
create or replace function okb.okb_list_mailboxes() returns jsonb
language plpgsql stable security definer set search_path=pg_catalog set "TimeZone" to 'UTC' as $$
declare a okb.actor;
begin
 a:=okb_private.read_actor();
 if a.actor_kind is distinct from 'human' or a.authority_class is distinct from 'administrator' then raise exception 'Only an administrator lists mailboxes' using errcode='42501'; end if;
 return jsonb_build_object('items',coalesce((select jsonb_agg(jsonb_build_object('name',m.name,'host',m.host,'port',m.port,'username',m.username,
  'address',m.address,'smtp_host',m.smtp_host,'smtp_port',m.smtp_port,'signature',m.signature,'signature_html',m.signature_html,'watch',m.watch,
  'updated_at',m.updated_at) order by m.name) from okb_private.mailbox m),'[]'::jsonb));
end $$;

-- Switches source-watch's check of a mailbox on or off, for an administrator; a refusal is logged. Answers the mailbox,
-- whether it is kept current, and the source its messages are copied to. Turning it off keeps where the check got to.
create or replace function okb.okb_set_mailbox_watch(p_name text, p_on boolean) returns jsonb
language plpgsql volatile security definer set search_path=pg_catalog as $$
declare a okb.actor; n text:=lower(btrim(coalesce(p_name,''))); m okb_private.mailbox;
begin
 perform okb_private.lock_writes(); a:=okb_private.current_actor();
 if a.actor_kind<>'human' or a.authority_class<>'administrator' then
  return okb_private.log_refusal('okb_set_mailbox_watch', 'Refused: only an administrator keeps a mailbox current', null, null, null);
 end if;
 update okb_private.mailbox set watch=coalesce(p_on,false) where name=n returning * into m;
 if m.name is null then raise exception 'No mailbox is named "%"', n using errcode='22023'; end if;
 return jsonb_build_object('name', m.name, 'watch', m.watch, 'source', 'mail_'||replace(m.name,'-','_'));
end $$;
revoke all on function okb_private.save_mailbox(text,text,int,text,text,text,int,text), okb_private.save_mailbox_signature(text,text,text)
 from public, anon, authenticated;
revoke all on function okb.okb_save_mailbox(text,text,int,text,text,text,int,text), okb.okb_save_mailbox_signature(text,text,text),
 okb.okb_list_mailboxes(), okb.okb_set_mailbox_watch(text,boolean) from public, anon;
grant execute on function okb.okb_save_mailbox(text,text,int,text,text,text,int,text), okb.okb_save_mailbox_signature(text,text,text),
 okb.okb_list_mailboxes(), okb.okb_set_mailbox_watch(text,boolean) to authenticated;

-- What the sources card shows an administrator: each mailbox and whether it is kept current, each calendar feed and each
-- source that sends alerts, with where its last check got to. Never an address, a secret or a password.
create or replace function okb.okb_list_watched() returns jsonb
language plpgsql stable security definer set search_path=pg_catalog as $$
declare a okb.actor;
begin
 a:=okb_private.read_actor();
 if a.actor_kind is distinct from 'human' or a.authority_class is distinct from 'administrator' then
  raise exception 'Only an administrator lists what OKB keeps current' using errcode='42501';
 end if;
 return jsonb_build_object(
  'mailboxes', coalesce((select jsonb_agg(jsonb_build_object('name', m.name, 'source', 'mail_'||replace(m.name,'-','_'), 'watch', m.watch,
    'last_checked', w.last_checked, 'last_copy', w.last_copy, 'copied', coalesce(w.copied,0), 'last_error', w.last_error) order by m.name)
   from okb_private.mailbox m left join okb_private.mailbox_watch w on w.name=m.name), '[]'::jsonb),
  'feeds', coalesce((select jsonb_agg(jsonb_build_object('label', f.label, 'source', f.source, 'scope', f.scope, 'last_checked', f.last_checked,
    'last_copy', f.last_copy, 'events', f.events, 'last_error', f.last_error) order by f.label) from okb_private.calendar_feed f), '[]'::jsonb),
  'alerts', coalesce((select jsonb_agg(jsonb_build_object('source', x.source, 'kind', x.kind, 'changed_at', x.changed_at,
    'last_alert', (select c.changed_at from okb_private.source_change c where c.source=x.source)) order by x.source)
   from okb_private.source_alert x), '[]'::jsonb));
end $$;
revoke all on function okb.okb_list_watched() from public, anon;
grant execute on function okb.okb_list_watched() to authenticated;

-- Called by the schedule schedule.sql sets up: calls source-watch with the jobs secret to check each mailbox kept current
-- (mode mail) or to fetch each calendar feed (mode calendar), only while there is one. Returns whether it called.
create or replace function okb_private.watch_dispatch(p_mode text) returns boolean
language plpgsql volatile security definer set search_path=pg_catalog as $$
declare address text; secret text;
begin
 if p_mode='mail' then
  if not exists (select 1 from okb_private.mailbox where watch) then return false; end if;
 elsif p_mode='calendar' then
  if not exists (select 1 from okb_private.calendar_feed) then return false; end if;
 else
  raise exception 'source-watch''s mode is mail or calendar' using errcode='22023';
 end if;
 select decrypted_secret into address from vault.decrypted_secrets where name='file_search_project_url';
 select decrypted_secret into secret from vault.decrypted_secrets where name='okb_jobs_secret';
 if address is null or secret is null then
  raise exception 'The project address or the jobs secret is missing from Vault: run schedule.sql' using errcode='55000';
 end if;
 perform net.http_post(url:=address||'/functions/v1/source-watch', body:=jsonb_build_object('mode', p_mode),
  headers:=jsonb_build_object('Content-Type','application/json','Authorization','Bearer '||secret), timeout_milliseconds:=150000);
 return true;
end $$;
revoke all on function okb_private.watch_dispatch(text) from public, anon, authenticated;

-- Checks that the person may give a source's rows: only a person who may read and change files in the source's scope,
-- and not a mailbox's or a calendar feed's source, which Real Agent copies itself. Items come only from a source's copy,
-- so a list of items that is not empty is refused. A refusal is logged. Answers as okb_private.note_new_items does.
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
 if exists (select 1 from okb_private.mailbox m where 'mail_'||replace(m.name, '-', '_')=s->>'source')
  or exists (select 1 from okb_private.calendar_feed f where f.source=s->>'source') then
  return okb_private.log_refusal('okb_note_new_items', 'Refused: Real Agent copies this source itself', s->>'scope', 'model', null);
 end if;
 if jsonb_typeof(coalesce(p_items, '[]'::jsonb))<>'array' or jsonb_array_length(coalesce(p_items, '[]'::jsonb))>0 then
  return okb_private.log_refusal('okb_note_new_items', 'Refused: new items come from a source''s copy', s->>'scope', 'model', null);
 end if;
 return okb_private.note_new_items(s->>'scope', s->>'source', p_object, '[]'::jsonb, p_history);
end $$;

notify pgrst, 'reload schema';

-- The schedule, as schedule.sql sets it: every 5 minutes a check of each mailbox kept current, calling source-watch only
-- while there is one.
select cron.schedule('okb-watch-mail', '*/5 * * * *', 'select okb_private.watch_dispatch(''mail'')');

insert into okb_private.schema_upgrade(id) values ('0033-mailbox') on conflict (id) do nothing;
