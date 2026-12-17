-- Disposable PostgreSQL only. Exercise the real approval, delivery and library paths.
begin;
create function pg_temp.check_step(ok boolean, problem text) returns void language plpgsql as $$
begin if ok is distinct from true then raise exception '%',problem; end if; end $$;
insert into auth.users(id,email) values ('51000000-0000-4000-8000-000000000001','steward@example.test');
insert into auth.sessions(id,user_id,not_after) values
  ('52000000-0000-4000-8000-000000000001','51000000-0000-4000-8000-000000000001',now()+interval '1 hour');
insert into private.steward_roles(user_id,active) values ('51000000-0000-4000-8000-000000000001',true);
insert into private.intake_settings values(true,encode(sha256(convert_to('synthetic','UTF8')),'hex'));
insert into public.members(id,name,member_type)
  select ('53000000-0000-4000-8000-00000000000'||i)::uuid, 'Fixture '||i, 'individual'
  from generate_series(1,6) i;
insert into public.applications(id,display_name,applicant_type,email,original_answers,member_id)
  select id, name, member_type, id::text||'@example.test','{}',id from public.members;
insert into public.contributions(id,title,publication_state) values
  ('54000000-0000-4000-8000-000000000001','Unpublished','hidden'),
  ('54000000-0000-4000-8000-000000000002','Preexisting','published');
insert into public.contribution_members values
  ('54000000-0000-4000-8000-000000000002','53000000-0000-4000-8000-000000000006');

set local request.jwt.claims='{"sub":"51000000-0000-4000-8000-000000000001","session_id":"52000000-0000-4000-8000-000000000001","role":"authenticated"}';
set local role authenticated;
do $$
declare
  i integer;
  app uuid;
  job uuid;
  claim jsonb;
begin
  for i in 1..5 loop
    app:=('53000000-0000-4000-8000-00000000000'||i)::uuid;
    job:=(public.membership_command(gen_random_uuid(),jsonb_build_object(
      'action','review-application','id',app,'revision',1,'reason','Review',
      'state',case when i=5 then 'declined' else 'approved' end,'applicant_message',''))->>'notification_id')::uuid;
    claim:=public.retry_notification(app,job,0);
    perform set_config('test.job'||i,job::text,true);
    perform set_config('test.lease'||i,claim->>'lease_id',true);
  end loop;
  perform public.membership_command(gen_random_uuid(),
    '{"action":"review-application","id":"53000000-0000-4000-8000-000000000004","revision":2,"reason":"Reopened","state":"pending"}');
end $$;
select pg_temp.check_step((select bool_and(welcomed_at is null) from public.members),'approval alone welcomed');
reset role;

-- Delivery before send completion, send completion before delivery, bounce,
-- superseded approval and a delivered non-approval.
set local role anon;
select public.record_email_delivery('synthetic','55000000-0000-4000-8000-000000000001','delivered',now());
do $$
declare i integer;
begin
  for i in 1..5 loop
    perform public.notification_result('synthetic',current_setting('test.job'||i)::uuid,
      current_setting('test.lease'||i)::uuid,'sent',('55000000-0000-4000-8000-00000000000'||i)::uuid,null);
  end loop;
end $$;
reset role;
select pg_temp.check_step((select count(*)=1 from public.members where welcomed_at is not null),'send accepted without delivery');
select pg_temp.check_step((select revision=2 and welcomed_at is not null from public.members where name='Fixture 1'),'early delivery missed');
set local role anon;
select public.record_email_delivery('synthetic','55000000-0000-4000-8000-000000000002','delivered',now());
select public.record_email_delivery('synthetic','55000000-0000-4000-8000-000000000002','delivered',now()+interval '1 second');
select public.record_email_delivery('synthetic','55000000-0000-4000-8000-000000000003','bounced',now());
select public.record_email_delivery('synthetic','55000000-0000-4000-8000-000000000003','delivered',now()-interval '1 second');
select public.record_email_delivery('synthetic','55000000-0000-4000-8000-000000000004','delivered',now());
select public.record_email_delivery('synthetic','55000000-0000-4000-8000-000000000005','delivered',now());
reset role;
set local role authenticated;
select pg_temp.check_step((select count(*)=2 from public.members where welcomed_at is not null),'incorrect welcome count');
select pg_temp.check_step((select revision=2 and welcomed_at is not null and membership_status='unconfirmed' and publication_state='draft'
  from public.members where name='Fixture 2'),'delivery coupled to status or duplicate');
select pg_temp.check_step((select count(*)=2 from public.member_events where event_type='onboarding_changed'),'duplicate welcome history');

do $$
declare
  first_id uuid:='53000000-0000-4000-8000-000000000001';
  second_id uuid:='53000000-0000-4000-8000-000000000002';
  third_id uuid:='53000000-0000-4000-8000-000000000003';
  existing_id uuid:='53000000-0000-4000-8000-000000000006';
  hidden_id uuid:='54000000-0000-4000-8000-000000000001';
  visibility jsonb:=jsonb_build_object('action','set-profile-visibility','id',first_id,'revision',2,'state','published','reason','Publish');
  entry jsonb:='{"title":"Group work","tags":[],"capital_forms":[]}';
  cid uuid;
  result jsonb;
  stamp timestamptz;
begin
  begin
    perform public.set_member_onboarding(gen_random_uuid(),jsonb_build_object('action','set-onboarding','id',first_id,
      'revision',1,'welcomed',false,'profile_reviewed',false,'first_contribution',false));
    raise exception 'stale manual edit erased automatic welcome';
  exception when sqlstate 'PT409' then null; end;
  result:=public.membership_command(gen_random_uuid(),visibility);
  select profile_reviewed_at into stamp from public.members where id=first_id;
  perform pg_temp.check_step(stamp is not null and (select revision=(result->>'revision')::integer and revision=3 from public.members where id=first_id),'publication returned stale revision');
  perform public.membership_command(gen_random_uuid(),visibility||'{"state":"hidden","revision":3}');
  perform public.membership_command(gen_random_uuid(),visibility||'{"revision":4}');
  perform pg_temp.check_step((select profile_reviewed_at=stamp and revision=5 from public.members where id=first_id),'republish changed review date');

  -- An edit to a legacy entry keeps its old credit. A new credit counts.
  perform public.save_contribution('54000000-0000-4000-8000-000000000002',1,
    entry||jsonb_build_object('contributor_ids',array[existing_id,second_id]),gen_random_uuid());
  perform pg_temp.check_step((select first_contribution_at is null from public.members where id=existing_id),'rewrote historical credit');
  select first_contribution_at into stamp from public.members where id=second_id;
  perform pg_temp.check_step(stamp is not null,'added contributor missed');
  perform public.save_contribution(hidden_id,1,entry||jsonb_build_object('contributor_ids',array[third_id]),gen_random_uuid());
  perform pg_temp.check_step((select first_contribution_at is null from public.members where id=third_id),'hidden credit counted');
  perform public.moderate_content('contributions',hidden_id,2,'published','Publish entry');
  perform pg_temp.check_step((select first_contribution_at is not null from public.members where id=third_id),'publication missed');
  cid:=(public.save_contribution(null,null,entry||jsonb_build_object('contributor_ids',array[second_id,first_id,first_id]),gen_random_uuid())->>'id')::uuid;
  perform public.save_contribution(cid,1,entry||'{"contributor_ids":[]}',gen_random_uuid());
  perform pg_temp.check_step((select first_contribution_at=stamp and revision=3 from public.members where id=second_id),'repeat credit changed date');
  perform pg_temp.check_step((select first_contribution_at is not null and revision=6 from public.members where id=first_id),'shared or removed credit lost');
  perform pg_temp.check_step((select count(*)=6 from public.member_events where event_type='onboarding_changed' and actor_label='Automatic'
    and changes->>'source_id' is not null and changes->'before'<>changes->'after'),'unexpected audit evidence');

  -- Explicit corrections survive webhook replay, republication and a later credit.
  perform public.set_member_onboarding(gen_random_uuid(),jsonb_build_object('action','set-onboarding','id',first_id,
    'revision',6,'welcomed',false,'profile_reviewed',false,'first_contribution',false));
  perform public.membership_command(gen_random_uuid(),visibility||'{"state":"hidden","revision":7}');
  perform public.membership_command(gen_random_uuid(),visibility||'{"revision":8}');
  perform public.save_contribution(null,null,entry||jsonb_build_object('contributor_ids',array[first_id]),gen_random_uuid());
end $$;
reset role;
set local role anon;
select public.record_email_delivery('synthetic','55000000-0000-4000-8000-000000000001','delivered',now()+interval '2 seconds');
select pg_temp.check_step((select bool_and(not (to_jsonb(m) ?| array['welcomed_at','profile_reviewed_at','first_contribution_at'])) from public.website_members m),'public data leaked');
reset role;
select pg_temp.check_step((select revision=9 and welcomed_at is null and profile_reviewed_at is null and first_contribution_at is null from public.members where name='Fixture 1'),'manual correction reversed');
select pg_temp.check_step((select count(*)=5 from private.notification_jobs),'checklist sent mail');
rollback;
