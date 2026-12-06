-- 0024-actor-provider-in-get-actor
-- base: new
-- okb_get_actor also gives provider, whether the signed-in actor is marked as Real Agent's staff, so Real Agent's
-- connector can leave Real Agent's staff out of a firm's active seats. The same text is in setup.sql. Safe to run
-- twice. Run as the postgres login.

-- ===================================================================
-- 8al. Who the caller is, for Real Agent's seat count. Upgrade 0024-actor-provider-in-get-actor.
-- ===================================================================
-- okb_get_actor also gives provider, whether the actor is marked as Real Agent's staff (0018). Real Agent's connector
-- reads it with actor_kind on each call, and writes both on the call's usage row, so its count of a firm's active seats
-- leaves out Real Agent's staff and agents. It gives nothing about another actor.
grant create on schema okb to okb_reader;
set role okb_reader;
create or replace function okb.okb_get_actor() returns jsonb
language plpgsql stable security definer set search_path=pg_catalog as $$
declare a okb.actor;
begin
 a:=okb_private.read_actor();
 return jsonb_build_object('actor_id',a.actor_id,'display_name',a.display_name,'actor_kind',a.actor_kind,
  'authority_class',a.authority_class,'requires_human_approval',a.requires_human_approval,
  'accountable_human_id',a.accountable_human_id,'accountable_human_name',okb_private.actor_name(a.accountable_human_id),
  'provider',a.provider);
end $$;
reset role;
revoke create on schema okb from okb_reader;
notify pgrst, 'reload schema';

insert into okb_private.schema_upgrade(id) values ('0024-actor-provider-in-get-actor') on conflict (id) do nothing;
