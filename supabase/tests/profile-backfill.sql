-- Run only on the disposable schema. The same repair must be safe twice.
begin;
insert into public.members(name,member_type,website,publication_state)
values ('Existing Profile','individual','https://www.example.test/shared/','published');
insert into public.applications(display_name,applicant_type,email,review_state,original_answers,revision) values
 ('First member','individual','one@example.test','approved',
  '{"location":"River","website":"garden.test","contribution-area":"Knowledge sharing, communications, private","telegram":"private"}',2),
 ('Second member','individual','two@example.test','approved',
  '{"contribution-area":["community-facilitation","other"],"preferred-contact":"private"}',2),
 ('Waiting','individual','ONE@example.test','pending','{}',1),
 ('Declined','individual','declined@example.test','declined','{}',2),
 ('Imported','individual','old@example.test','legacy_active','{}',1),
 (' Existing  PROFILE ','individual','name@example.test','approved','{}',2),
 ('Shared site','individual','site@example.test','approved','{"website":"http://example.test/shared"}',2),
 ('Same email','individual','same@example.test','approved','{}',2),
 ('Also approved','individual','Same@example.test','approved','{}',2),
 ('Linked','individual','linked@example.test','approved','{}',2),
 ('Previously unlinked','individual','detached@example.test','approved','{}',3),
 ('Needs review','individual','LINKED@example.test','approved','{}',2);
update public.applications set member_id=(select id from public.members) where display_name='Linked';
insert into public.review_events(application_id,event_type,reviewed_revision,resulting_revision)
  select id,'approved',revision-1,revision from public.applications where review_state='approved';
insert into public.review_events(application_id,event_type,reviewed_revision,resulting_revision)
  select id,'profile_linked',2,3 from public.applications where display_name='Previously unlinked';
\ir ../../scripts/backfill-approved-profiles.sql
\ir ../../scripts/backfill-approved-profiles.sql
do $$
begin
  if (select count(*) from public.members)<>3
    or (select count(*) from public.applications where revision=3 and member_id is not null
      and review_state='approved' and display_name in ('First member','Second member'))<>2
    or (select count(*) from public.review_events where changes->>'created_draft'='true'
      and event_type='profile_linked' and actor_id is null and resulting_revision=3)<>2
    or exists(select 1 from private.notification_jobs)
  then raise exception 'Unexpected profiles, decisions, link history or email'; end if;
  if not exists(select 1 from public.members where name='First member' and location='River'
      and website='https://garden.test' and contribution_areas=array['Knowledge sharing','Communications'])
    or not exists(select 1 from public.members where name='Second member' and location=''
      and website is null and contribution_areas=array['Community facilitation'])
    or exists(select 1 from public.members m where name<>'Existing Profile' and
      (publication_state<>'draft' or membership_status<>'unconfirmed' or to_jsonb(m)::text like '%private%'))
  then raise exception 'Unexpected data in backfilled profiles'; end if;
end $$;
rollback;
