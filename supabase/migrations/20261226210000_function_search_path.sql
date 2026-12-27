-- Every function in the application schemas looks built-in names up in pg_catalog first and the
-- caller's temporary schema last. An empty search_path leaves that schema first for type names, which
-- a security definer function must not do. Bodies, owners, grants and other settings are unchanged.
--
-- This covers functions that run as their caller too: a security definer function calls many of them,
-- they run with its owner's rights then, and each one's own setting applies while it runs.
-- supabase/tests/function-search-path.sql fails when a later function goes back to an empty path.
do $$
declare
  target record;
begin
  for target in
    select p.oid::regprocedure as signature
    from pg_catalog.pg_proc p
    join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname in ('public', 'private', 'weave', 'weave_workspace', 'weave_speech_quota_private')
      and 'search_path=""' = any (p.proconfig)
      and not exists (select from pg_catalog.pg_depend d
        where d.classid = 'pg_catalog.pg_proc'::pg_catalog.regclass and d.objid = p.oid and d.deptype = 'e')
    order by p.oid
  loop
    execute pg_catalog.format('alter routine %s set search_path = pg_catalog, pg_temp', target.signature);
  end loop;
end
$$;
