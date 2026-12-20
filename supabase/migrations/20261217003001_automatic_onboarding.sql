-- Onboarding follows new events only. Keep manual dates and corrections intact.
-- These helpers run inside the existing authorized write paths. No new API.
create function private.complete_onboarding_step(
  p_member uuid, p_field text, p_actor uuid, p_source uuid
) returns void language plpgsql security invoker set search_path='' as $$
declare
  m public.members;
  recorded timestamptz;
  previous jsonb;
  message text;
begin
  -- Contributors reference the same member via a foreign key. Do not upgrade
  -- their key-share locks to a conflicting FOR UPDATE lock.
  select * into strict m from public.members where id=p_member for no key update;
  if p_field not in ('welcomed_at','profile_reviewed_at','first_contribution_at')
    or p_field is null then raise exception 'Unknown onboarding step'; end if;
  if to_jsonb(m)->>p_field is not null then return; end if;
  -- An explicit uncheck is a correction. Redelivery, republication and
  -- subsequent credits must not silently reverse it.
  if exists (select 1 from public.member_events e
    where e.member_id=p_member and e.event_type='onboarding_changed'
      and e.changes->'before'->>p_field is not null
      and e.changes->'after'->p_field='null'::jsonb) then return; end if;

  recorded:=clock_timestamp();
  previous:=jsonb_build_object('welcomed_at',m.welcomed_at,
    'profile_reviewed_at',m.profile_reviewed_at,'first_contribution_at',m.first_contribution_at);
  message:=case p_field
    when 'welcomed_at' then 'Approval email delivered.'
    when 'profile_reviewed_at' then 'Member profile published.'
    when 'first_contribution_at' then 'First contribution credited in the published library.'
  end;
  -- Publication already advanced the revision in this same transaction.
  -- Independent email and library writes invalidate any stale member forms.
  update public.members set
    welcomed_at=case when p_field='welcomed_at' then recorded else welcomed_at end,
    profile_reviewed_at=case when p_field='profile_reviewed_at' then recorded else profile_reviewed_at end,
    first_contribution_at=case when p_field='first_contribution_at' then recorded else first_contribution_at end,
    updated_at=recorded,
    revision=revision+case when p_field='profile_reviewed_at' then 0 else 1 end
  where id=p_member returning * into m;
  -- The actor is the steward behind the source action, not a webhook identity.
  insert into public.member_events(member_id,actor_id,actor_label,event_type,revision,reason,changes,created_at)
    values(m.id,p_actor,'Automatic','onboarding_changed',m.revision,message,
      jsonb_build_object('before',previous,'after',previous||jsonb_build_object(p_field,recorded),
        'source',p_field,'source_id',p_source),recorded);
end $$;
revoke all on function private.complete_onboarding_step(uuid,text,uuid,uuid) from public,anon,authenticated;

create or replace function private.finish_notification(p_job_id uuid,p_lease uuid,p_status text,p_provider_message_id uuid,p_failure_code text)
returns jsonb language plpgsql security invoker set search_path='' as $$
begin
  if p_status is null or p_status not in ('sent','failed','skipped','needs_review')
    or (p_provider_message_id is not null and p_status<>'sent')
    or (p_failure_code is not null and p_status='sent') then
    raise sqlstate 'PT400' using message='invalid_notification_result';
  end if;
  -- Match retry_notification and membership decisions: lock the application
  -- before its job. An early webhook may already be waiting to credit it.
  if p_status='sent' and p_provider_message_id is not null then
    perform 1 from private.notification_jobs j join public.applications a on a.id=j.application_id
      where j.id=p_job_id and j.channel='decision' and j.decision_state='approved'
        and j.status='sending' and j.lease_id=p_lease
      for share of a;
  end if;
  update private.notification_jobs set status=p_status,provider_message_id=p_provider_message_id,
    failure_code=p_failure_code,updated_at=now()
    where id=p_job_id and lease_id=p_lease and status='sending';
  if not found then raise sqlstate 'PT409' using message='notification_lease_conflict'; end if;
  return '[]'::jsonb;
end $$;

-- Delivery can be committed before or after the send result. Both paths
-- serialize on the message ID and then read the two records together.
create function private.onboarding_delivery() returns trigger
language plpgsql security invoker set search_path='' as $$
declare
  approved record;
begin
  perform pg_advisory_xact_lock(hashtextextended(new.provider_message_id::text,3));
  select a.member_id,e.actor_id,e.id into approved
    from private.notification_jobs j
    join private.email_delivery_outcomes d using(provider_message_id)
    join public.applications a on a.id=j.application_id
    join public.review_events e on e.id=j.review_event_id and e.application_id=a.id
    where j.provider_message_id=new.provider_message_id
      and j.channel='decision' and j.decision_state='approved' and j.status='sent'
      and d.outcome='delivered' and a.review_state='approved' and a.member_id is not null
      and e.event_type='approved' and e.actor_id is not null and e.resulting_revision=a.revision
      and lower(trim(j.recipient_email))=lower(trim(a.email))
    for share of a;
  if found then
    perform private.complete_onboarding_step(approved.member_id,'welcomed_at',approved.actor_id,approved.id);
  end if;
  return null;
end $$;
revoke all on function private.onboarding_delivery() from public,anon,authenticated;
create trigger onboarding_delivery after insert or update on private.email_delivery_outcomes
  for each row when (new.outcome='delivered') execute function private.onboarding_delivery();
create trigger onboarding_send_result after insert or update of provider_message_id,status on private.notification_jobs
  for each row when (new.channel='decision' and new.decision_state='approved'
    and new.status='sent' and new.provider_message_id is not null)
  execute function private.onboarding_delivery();

create function private.onboarding_publication() returns trigger
language plpgsql security invoker set search_path='' as $$
begin
  perform private.complete_onboarding_step(new.member_id,'profile_reviewed_at',new.actor_id,new.id);
  return null;
end $$;
revoke all on function private.onboarding_publication() from public,anon,authenticated;
create trigger onboarding_publication after insert on public.member_events
  for each row when (new.event_type='visibility_changed' and new.changes->>'after'='published'
    and new.changes->>'before'<>'published')
  execute function private.onboarding_publication();

-- Credits count on publication. An item can be published first and credited
-- later, or gain its contributors while still hidden or in draft.
create function private.onboarding_library() returns trigger
language plpgsql security invoker set search_path='' as $$
declare
  contributor uuid;
begin
  -- Data imports have no steward and do not imply an onboarding event.
  if auth.uid() is null then return null; end if;
  if tg_table_name='contribution_members' then
    if exists(select 1 from public.contributions where id=new.contribution_id and publication_state='published') then
      perform private.complete_onboarding_step(new.member_id,'first_contribution_at',auth.uid(),new.contribution_id);
    end if;
  else
    for contributor in select member_id from public.contribution_members
      where contribution_id=new.id order by member_id loop
      perform private.complete_onboarding_step(contributor,'first_contribution_at',auth.uid(),new.id);
    end loop;
  end if;
  return null;
end $$;
revoke all on function private.onboarding_library() from public,anon,authenticated;
create trigger onboarding_credit after insert on public.contribution_members
  for each row execute function private.onboarding_library();
create trigger onboarding_library_publication after update of publication_state on public.contributions
  for each row when (new.publication_state='published' and old.publication_state<>'published')
  execute function private.onboarding_library();

-- Keep existing credits instead of deleting and reinserting them on every
-- edit. Only newly added credits fire the trigger. Order member locks by ID.
create or replace function private.save_contribution(p_id uuid,p_revision integer,p_payload jsonb,p_request_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare credits uuid[]; cid uuid; rev integer; mid uuid; prior private.content_requests; command jsonb; answer jsonb; begin
  if auth.uid() is null or not private.is_active_steward() then raise sqlstate 'PT403' using message='steward_required'; end if;
  if p_request_id is null then raise sqlstate 'PT400' using message='invalid_request_id'; end if;
  command:=jsonb_build_object('id',p_id,'revision',p_revision,'payload',p_payload);
  perform pg_advisory_xact_lock(hashtextextended(p_request_id::text,1));
  select * into prior from private.content_requests where request_id=p_request_id;
  if found then
    if prior.actor_id<>auth.uid() or prior.command<>command then raise sqlstate 'PT409' using message='request_conflict'; end if;
    return prior.result;
  end if;
  if jsonb_typeof(p_payload)<>'object' or p_payload is null
    or char_length(trim(coalesce(p_payload->>'title',''))) not between 1 and 200
    or octet_length(p_payload::text)>30000
    or jsonb_typeof(p_payload->'contributor_ids') is distinct from 'array'
    or jsonb_array_length(p_payload->'contributor_ids')>50
    or jsonb_typeof(p_payload->'tags') is distinct from 'array'
    or jsonb_typeof(p_payload->'capital_forms') is distinct from 'array' then
    raise sqlstate 'PT400' using message='invalid_contribution'; end if;
  if p_id is null then
    insert into public.contributions(title,publication_state) values(trim(p_payload->>'title'),'published') returning id,revision into cid,rev;
  else
    select id,revision into cid,rev from public.contributions where id=p_id for update;
    if not found then raise sqlstate 'PT404' using message='content_not_found'; end if;
    if p_revision is null or rev<>p_revision then raise sqlstate 'PT409' using message='revision_conflict'; end if;
    rev:=rev+1;
  end if;
  update public.contributions set title=trim(p_payload->>'title'),description=coalesce(p_payload->>'description',''),
    contribution_type=nullif(p_payload->>'contribution_type',''),stage=nullif(p_payload->>'stage',''),
    capital_forms=array(select jsonb_array_elements_text(p_payload->'capital_forms')),
    tier=nullif(p_payload->>'tier',''),terms=coalesce(p_payload->>'terms',''),license=nullif(p_payload->>'license',''),
    tags=array(select jsonb_array_elements_text(p_payload->'tags')),revision=rev,updated_at=now() where id=cid;
  credits:=array(select distinct v::uuid from jsonb_array_elements_text(p_payload->'contributor_ids') t(v) order by 1);
  delete from public.contribution_members where contribution_id=cid and not (member_id=any(credits));
  foreach mid in array credits loop
    if not exists(select 1 from public.members where id=mid) then raise sqlstate 'PT400' using message='invalid_contributor'; end if;
    insert into public.contribution_members values(cid,mid) on conflict do nothing;
  end loop;
  insert into public.content_events(contribution_id,actor_id,actor_label,action,revision)
    values(cid,auth.uid(),(select email from auth.users where id=auth.uid()),case when p_id is null then 'created' else 'updated' end,rev);
  answer:=jsonb_build_object('id',cid,'revision',rev);
  insert into private.content_requests values(p_request_id,auth.uid(),command,answer);
  return answer;
end $$;
