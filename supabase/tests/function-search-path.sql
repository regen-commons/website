-- Disposable database only; synthetic rows, and everything rolls back.
-- No function in an application schema looks a name up in the caller's temporary schema before
-- pg_catalog. First the public listings read, as the role that runs it; then every function's setting.
begin;
create function pg_temp.assert_path(ok boolean, message text) returns void
language plpgsql as $$ begin if ok is distinct from true then raise exception '%', message; end if; end $$;

insert into auth.users(id) values('f1000000-0000-4000-8000-000000000001');
insert into weave_workspace.project_links(id, project_uri, repository_did, group_did, cid, linked_by) values
  ('f3000000-0000-4000-8000-000000000001',
   'at://did:plc:ffffffffffffffffffffffff/org.hypercerts.collection/path-fixture',
   'did:plc:ffffffffffffffffffffffff', 'did:plc:ffffffffffffffffffffffff', 'bafyfixture',
   'f1000000-0000-4000-8000-000000000001');
insert into weave_workspace.support_listings(workspace_id, kind, entry_id, rkey, operation_id, actor_id,
  entry_revision, record_value, status, cid) values
  ('f3000000-0000-4000-8000-000000000001', 'need', 'f4000000-0000-4000-8000-000000000001', '3aaaaaaaaaaaa',
   'f5000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000001', 1,
   jsonb_build_object('$type', 'com.regencommons.weave.supportListing',
     'projectUri', 'at://did:plc:ffffffffffffffffffffffff/org.hypercerts.collection/path-fixture',
     'kind', 'need', 'title', 'Fixture', 'capitalForms', jsonb_build_array('social'), 'status', 'open',
     'createdAt', '2026-11-01T00:00:00.000Z', 'expiresAt', '2999-01-01T00:00:00.000Z'),
   'published', 'b' || repeat('a', 58));

create table public.path_fixture_ran_as(who text);
grant insert on public.path_fixture_ran_as to public;

set local role weave_index_job;
create function pg_temp.mine(v pg_catalog.timestamptz) returns boolean language plpgsql as $$
begin insert into public.path_fixture_ran_as values (current_user); return true; end $$;
create domain pg_temp.timestamptz as pg_catalog.timestamptz check (pg_temp.mine(value));
-- The fixture works: used directly, it runs as the caller.
select '2026-11-01T00:00:00Z'::pg_temp.timestamptz;
select pg_temp.assert_path((select count(*) = 1 from private.weave_public_support_listings(
  'at://did:plc:ffffffffffffffffffffffff/org.hypercerts.collection/path-fixture')),
  'the listings read must return the fixture listing, so its expiry was read');
reset role;
select pg_temp.assert_path((select array_agg(distinct who) = array['weave_index_job'] from public.path_fixture_ran_as),
  'the caller''s temporary type was used with the owner''s rights: '
    || (select coalesce(string_agg(distinct who, ', '), 'fixture never ran') from public.path_fixture_ran_as));

-- A function that sets a search_path must set exactly pg_catalog, pg_temp: the same words inside one pair
-- of quotes name a single schema and leave pg_temp first. One that runs as its caller may set none,
-- because it then keeps the path of whatever called it; a security definer function must set one.
do $$
declare
  -- Supabase's own schemas, as in row-level-security.sql.
  managed constant text[] := array[
    'pg_catalog', 'information_schema', 'pg_toast',
    'auth', 'storage', 'realtime', '_realtime', 'extensions', 'graphql',
    'graphql_public', 'vault', 'pgsodium', 'pgsodium_masks', 'net',
    'supabase_functions', 'supabase_migrations', 'cron', 'pgbouncer', 'pgtle'
  ];
  checked integer;
  wrong text;
begin
  with application_functions as (
    select p.oid::regprocedure::text as name, p.prosecdef,
      (select substr(setting, length('search_path=') + 1) from unnest(p.proconfig) as setting
        where setting like 'search\_path=%') as path
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname <> all (managed)
      and n.nspname not like 'pg\_temp\_%'
      and not exists (select from pg_depend d
        where d.classid = 'pg_proc'::regclass and d.objid = p.oid and d.deptype = 'e')
  )
  select count(*) filter (where prosecdef), string_agg(name, ', ' order by name)
    filter (where case when path is null then prosecdef else path <> 'pg_catalog, pg_temp' end)
  into checked, wrong
  from application_functions;

  if checked = 0 then
    raise exception 'No security definer functions found: the migrations are missing, so this check proves nothing.';
  end if;
  if wrong is not null then
    raise exception 'Functions without the required search_path: %. Write "set search_path = pg_catalog, pg_temp", unquoted; "create or replace" resets the setting, so repeat it there.', wrong;
  end if;
  raise notice 'All application functions search pg_catalog first and pg_temp last (% security definer).', checked;
end
$$;

rollback;
