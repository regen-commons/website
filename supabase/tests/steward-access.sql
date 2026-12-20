-- Run as the database owner against a disposable or empty pilot database.
-- All synthetic records, users, and sessions roll back, including on assertion failure.
begin;
create function pg_temp.assert_true(ok boolean, message text) returns void
language plpgsql as $$ begin if ok is distinct from true then raise exception '%', message; end if; end $$;

set local test.onboarding_command='{"action":"set-onboarding","id":"93000000-0000-4000-8000-000000000001","revision":1,"welcomed":true,"profile_reviewed":false,"first_contribution":true}';
create function pg_temp.expect_onboarding_denied() returns void
language plpgsql as $$
begin
  perform public.set_member_onboarding('96000000-0000-4000-8000-000000000001',current_setting('test.onboarding_command')::jsonb);
  raise exception 'unauthorized onboarding write or replay succeeded';
exception when sqlstate 'PT403' then null;
end $$;

insert into auth.users (id, email) values
  ('91000000-0000-4000-8000-000000000001', 'db-steward@example.test'),
  ('91000000-0000-4000-8000-000000000002', 'db-visitor@example.test');
insert into auth.sessions (id, user_id, not_after) values
  ('92000000-0000-4000-8000-000000000001', '91000000-0000-4000-8000-000000000001', now() + interval '1 hour'),
  ('92000000-0000-4000-8000-000000000002', '91000000-0000-4000-8000-000000000002', now() + interval '1 hour'),
  ('92000000-0000-4000-8000-000000000003', '91000000-0000-4000-8000-000000000001', now() - interval '1 hour');
insert into private.steward_roles(user_id, active) values ('91000000-0000-4000-8000-000000000001', true);
insert into public.members(id, name, member_type, publication_state) values
  ('93000000-0000-4000-8000-000000000001', 'Synthetic draft person', 'individual', 'draft'),
  ('93000000-0000-4000-8000-000000000002', 'Synthetic published organization', 'organization', 'published');
insert into public.applications(id, display_name, applicant_type, email, original_answers, member_id) values
  ('94000000-0000-4000-8000-000000000001', 'Synthetic applicant', 'individual', 'applicant@example.test', '{"constraints":"private synthetic answer"}', '93000000-0000-4000-8000-000000000001');
insert into public.affiliations values ('93000000-0000-4000-8000-000000000001', '93000000-0000-4000-8000-000000000002');
insert into public.contributions(id, title) values ('95000000-0000-4000-8000-000000000001', 'Synthetic guide');
insert into public.contribution_members values ('95000000-0000-4000-8000-000000000001', '93000000-0000-4000-8000-000000000001');
insert into public.review_events(application_id, actor_id, event_type, reviewed_revision, note) values
  ('94000000-0000-4000-8000-000000000001', null, 'synthetic_capture', 1, 'No approval implied');

set local role anon;
select pg_temp.assert_true(not has_function_privilege(current_user,'public.set_member_onboarding(uuid,jsonb)','execute'),
  'anon can change onboarding');
select pg_temp.assert_true(not exists(select 1 from unnest(array['welcomed_at','profile_reviewed_at','first_contribution_at']) col
  where has_column_privilege(current_user,'public.members',col,'select')), 'anonymous column grant leaked onboarding');
select pg_temp.assert_true(not exists(select 1 from public.website_members m
  where to_jsonb(m) ?| array['welcomed_at','profile_reviewed_at','first_contribution_at']), 'public view leaked onboarding');
do $$ begin
  begin perform * from public.applications; raise exception 'anon read private answers'; exception when insufficient_privilege then null; end;
  begin perform * from public.members; raise exception 'public projection activated unexpectedly'; exception when insufficient_privilege then null; end;
  begin perform public.steward_access(); raise exception 'anon called role RPC'; exception when insufficient_privilege then null; end;
end $$;
reset role;

set local request.jwt.claims = '{"sub":"91000000-0000-4000-8000-000000000002","role":"authenticated","session_id":"92000000-0000-4000-8000-000000000002","user_metadata":{"steward":true,"role":"admin"}}';
set local role authenticated;
select pg_temp.assert_true(not public.steward_access(), 'authentication or editable metadata granted stewardship');
select pg_temp.expect_onboarding_denied();
do $$ declare t text; visible integer; begin
  foreach t in array array['applications','members','affiliations','contributions','contribution_members','review_events'] loop
    execute format('select count(*) from public.%I', t) into visible;
    if visible <> 0 then raise exception 'non-steward read %', t; end if;
  end loop;
  begin update private.steward_roles set active=true; raise exception 'user granted their own role'; exception when insufficient_privilege then null; end;
end $$;
reset role;

set local request.jwt.claims = '{"sub":"91000000-0000-4000-8000-000000000001","role":"authenticated","session_id":"92000000-0000-4000-8000-000000000001"}';
set local role authenticated;
select pg_temp.assert_true(public.steward_access(), 'active steward denied');
select pg_temp.assert_true((select original_answers->>'constraints' = 'private synthetic answer' from public.applications where id='94000000-0000-4000-8000-000000000001'), 'private answers inaccessible');
select pg_temp.assert_true((select count(*)=1 from public.affiliations where member_id='93000000-0000-4000-8000-000000000001'), 'affiliation lost');
select pg_temp.assert_true((select count(*)=1 from public.contribution_members where member_id='93000000-0000-4000-8000-000000000001'), 'contributor relation lost');
select pg_temp.assert_true((select count(*)=1 from public.review_events where application_id='94000000-0000-4000-8000-000000000001'), 'history inaccessible');
do $$ begin
  begin update public.members set publication_state='published'; raise exception 'steward published without authority'; exception when insufficient_privilege then null; end;
  begin update public.applications set review_state='accepted'; raise exception 'steward accepted without authority'; exception when insufficient_privilege then null; end;
  begin insert into private.steward_roles(user_id,active) values ('91000000-0000-4000-8000-000000000002',true); raise exception 'steward granted roles'; exception when insufficient_privilege then null; end;
end $$;
-- Historical imports have no acting steward. Clients cannot call automation helpers.
select pg_temp.assert_true(not exists(
  select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
  where n.nspname='private' and p.proname in (
    'complete_onboarding_step','onboarding_delivery','onboarding_publication','onboarding_library'
  ) and (p.prosecdef or has_function_privilege('anon',p.oid,'execute')
    or has_function_privilege('authenticated',p.oid,'execute'))
),'automation helper exposed or elevated');
do $$
declare
  cmd jsonb:=current_setting('test.onboarding_command')::jsonb;
  request uuid:='96000000-0000-4000-8000-000000000001';
  saved jsonb;
  updated jsonb;
  bad jsonb;
begin
  perform pg_temp.assert_true((select bool_and(welcomed_at is null and profile_reviewed_at is null
    and first_contribution_at is null) from public.members),'inferred a checklist from existing activity');
  begin update public.members set welcomed_at=now(); raise exception 'direct onboarding change succeeded';
    exception when insufficient_privilege then null; end;
  foreach bad in array array[
    cmd-'welcomed',cmd||'{"profile_reviewed":"yes"}',cmd||'{"first_contribution":null}',
    cmd||'{"membership_status":"active"}',cmd||'{"first_contribution_at":"2020-01-01"}'
  ] loop
    begin perform public.set_member_onboarding(gen_random_uuid(),bad);
      raise exception 'invalid checklist accepted';
    exception when sqlstate 'PT400' then null; end;
  end loop;
  saved:=public.set_member_onboarding(request,cmd);
  perform pg_temp.assert_true(saved=public.set_member_onboarding(request,cmd),'checklist replay changed');
  perform pg_temp.assert_true((select count(*)=1 from public.member_events where event_type='onboarding_changed'
    and actor_id=auth.uid() and revision=2 and changes->'after'->>'welcomed_at' is not null),
    'expected one attributed checklist event');
  begin perform public.set_member_onboarding(request,cmd||'{"welcomed":false}');
    raise exception 'request ID reused';
  exception when sqlstate 'PT409' then null; end;
  begin perform public.set_member_onboarding(gen_random_uuid(),cmd);
    raise exception 'stale checklist accepted';
  exception when sqlstate 'PT409' then null; end;
  begin perform public.set_member_onboarding(gen_random_uuid(),cmd||'{"revision":2}');
    raise exception 'unchanged checklist accepted';
  exception when sqlstate 'PT400' then null; end;
  updated:=public.set_member_onboarding(gen_random_uuid(),
    cmd||'{"revision":2,"profile_reviewed":true,"first_contribution":false}');
  perform pg_temp.assert_true(saved#>>'{event,changes,after,welcomed_at}'=updated#>>'{event,changes,after,welcomed_at}',
    'existing completion date lost');
  perform pg_temp.assert_true((select revision=3 and welcomed_at is not null and profile_reviewed_at is not null
    and first_contribution_at is null and publication_state='draft' and membership_status='unconfirmed'
    from public.members where id=(cmd->>'id')::uuid),'correction changed unrelated member state');
  perform pg_temp.assert_true((select review_state='pending' and revision=1 from public.applications
    where member_id=(cmd->>'id')::uuid),'checklist changed application');
  perform pg_temp.assert_true((select count(*)=1 from public.contribution_members),'checklist changed credits');
  perform pg_temp.assert_true((select count(*)=2 from public.member_events where event_type='onboarding_changed'),
    'unexpected checklist history');
end $$;
reset role;
select pg_temp.assert_true((select count(*)=0 from private.notification_jobs),'checklist sent notifications');

update private.steward_roles set active=false where user_id='91000000-0000-4000-8000-000000000001';
set local role authenticated;
select pg_temp.assert_true(not public.steward_access(), 'revoked role still has access');
select pg_temp.expect_onboarding_denied();
select pg_temp.assert_true((select count(*)=0 from public.applications), 'revoked role bypassed RLS');
reset role;
update private.steward_roles set active=true where user_id='91000000-0000-4000-8000-000000000001';
set local request.jwt.claims = '{"sub":"91000000-0000-4000-8000-000000000001","role":"authenticated","session_id":"92000000-0000-4000-8000-000000000003"}';
set local role authenticated;
select pg_temp.assert_true(not public.steward_access(), 'expired session still has access');
select pg_temp.expect_onboarding_denied();
select pg_temp.assert_true((select count(*)=0 from public.applications), 'expired session bypassed RLS');
reset role;
set local request.jwt.claims = '{"sub":"91000000-0000-4000-8000-000000000001","role":"authenticated","session_id":"92000000-0000-4000-8000-000000000001"}';
delete from auth.sessions where id='92000000-0000-4000-8000-000000000001';
set local role authenticated;
select pg_temp.assert_true(not public.steward_access(), 'revoked session still has access');
select pg_temp.expect_onboarding_denied();
select pg_temp.assert_true((select count(*)=0 from public.applications), 'revoked session bypassed RLS');
reset role;
rollback;
select 'PASS: anon, visitor, metadata spoofing, active steward, relationships, decision writes, role revocation, session expiry/revocation; all synthetic data rolled back' as result;
