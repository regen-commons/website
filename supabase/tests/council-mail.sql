begin;
create function pg_temp.check_mail(ok boolean) returns void language plpgsql as $$
begin if ok is distinct from true then raise exception 'mail assertion failed'; end if; end $$;
insert into auth.users(id,email,email_confirmed_at) values('91000000-0000-4000-8000-000000000001','sender@example.test',now());
insert into auth.sessions(id,user_id) values('92000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000001');
insert into private.steward_roles(user_id,active) values('91000000-0000-4000-8000-000000000001',true);
insert into private.intake_settings(secret_sha256) values(encode(sha256(convert_to('fixture','UTF8')),'hex'));
insert into public.applications(display_name,applicant_type,email,review_state,original_answers)
values ('First','individual','first@example.test','legacy_active','{}'),
('Second','individual','second@example.test','pending','{}'),
('Org','organization','org@example.test','approved','{}'),
('Opt out','individual','omit@example.test','approved','{}');
insert into public.applications(id,display_name,applicant_type,email,review_state,original_answers) values
 ('93000000-0000-4000-8000-000000000001','Excluded','individual','exclude@example.test','approved','{}'),
 ('93000000-0000-4000-8000-000000000002','Bounce','individual','bounce@example.test','approved','{}');
insert into private.notification_jobs(application_id,channel,status,attempts,provider_message_id) values
 ('93000000-0000-4000-8000-000000000002','receipt','sent',1,'94000000-0000-4000-8000-000000000001');
insert into private.email_delivery_outcomes values ('94000000-0000-4000-8000-000000000001','bounced',now());
insert into private.mail_opt_out values ('omit@example.test');
set local role anon;
do $$ begin
 begin perform public.council_messages('{"op":"list"}');raise exception 'anonymous'; exception when insufficient_privilege then null; end;
 begin perform public.council_dispatch('wrong',null,null);raise exception 'secret'; exception when sqlstate 'PT403' then null; end;
end $$;
select public.council_dispatch('fixture',null,null);
reset role;
set local request.jwt.claims='{"sub":"91000000-0000-4000-8000-000000000001","session_id":"92000000-0000-4000-8000-000000000001"}';
set local role authenticated;
do $$ begin
 begin perform public.council_messages('{"op":"list"}');raise exception 'sender'; exception when sqlstate 'PT403' then null; end;
end $$;
reset role;
update private.steward_roles set can_send_mail=true;
set local role authenticated;
select pg_temp.check_mail(jsonb_array_length(public.council_messages('{"op":"list"}')->'audience')=2);
select public.council_messages(jsonb_build_object('op','schedule','revision',0,'id',gen_random_uuid(),'excluded',jsonb_build_array('93000000-0000-4000-8000-000000000001'),'subject','Invitation','body','Hi','send_at',now()+interval '1 day'));
reset role;
select pg_temp.check_mail(public.council_dispatch('fixture',null,null) is null);
insert into public.applications(display_name,applicant_type,email,review_state,original_answers,submitted_at) values
 ('Later','individual','EXCLUDE@example.test','approved','{}',now()+interval '1 minute'),
 ('Later bounce','individual','BOUNCE@example.test','approved','{}',now()+interval '1 minute');
update public.applications set review_state='approved' where email='second@example.test';
update private.council_mail set send_at=now();
do $$ declare job jsonb; retry jsonb; begin
 job:=public.council_dispatch('fixture',null,null);
 perform pg_temp.check_mail(job->'addresses'='["first@example.test","second@example.test"]'::jsonb);
 perform pg_temp.check_mail(public.council_dispatch('fixture',null,null) is null);
 update private.council_mail set retry_at=now();
 retry:=public.council_dispatch('fixture',null,null);
 perform pg_temp.check_mail(retry->>'key'=job->>'key' and retry->>'lease'<>job->>'lease');
 perform public.council_dispatch('fixture',(retry->>'lease')::uuid,array[gen_random_uuid(),gen_random_uuid()]);
 perform pg_temp.check_mail(public.council_dispatch('fixture',null,null) is null);
end $$;
-- A test can only go to the authenticated sender, even with a forged address.
set local role authenticated;
select public.council_messages(jsonb_build_object('op','test','revision',0,'id',gen_random_uuid(),
 'subject','Test','body','Hi','addresses',jsonb_build_array('other@example.test')));
reset role;
select pg_temp.check_mail(public.council_dispatch('fixture',null,null)->'addresses'='["sender@example.test"]'::jsonb);
set local role authenticated;
do $$ declare draft uuid:=gen_random_uuid(); cmd jsonb; begin
 cmd:=jsonb_build_object('id',draft,'subject','Cancel','body','Message','op','draft','revision',0);
 perform public.council_messages(cmd);
 perform public.council_messages(cmd||jsonb_build_object('op','schedule','revision',1,'send_at',now()+interval '5 minutes'));
 begin perform public.council_messages(cmd); raise exception 'stale edit'; exception when sqlstate 'PT409' then null; end;
 perform public.council_messages(cmd||'{"op":"cancel","revision":2}'::jsonb);
 perform public.council_messages(jsonb_build_object('op','schedule','revision',0,'id',gen_random_uuid(),
   'subject','Revocation','body','Hi','send_at',now()+interval '5 minutes'));
end $$;
reset role;
update private.council_mail set send_at=now();
update private.steward_roles set can_send_mail=false;
select pg_temp.check_mail(public.council_dispatch('fixture',null,null) is null);
select pg_temp.check_mail((select state='failed' from private.council_mail where subject='Revocation'));
select pg_temp.check_mail((select state='cancelled' from private.council_mail where subject='Cancel'));
rollback;
