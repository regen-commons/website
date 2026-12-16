-- Only stewards can see these hints. A shared name, URL or mailbox does not
-- prove identity. Return the reason, never another applicant's contact details.
create function public.application_profile_matches(p_application_id uuid)
returns jsonb language sql stable security invoker set search_path='' as $$
  with source as (
    select a.id, a.applicant_type,
      lower(trim(regexp_replace(a.display_name,'[[:space:]]+',' ','g'))) as name_key,
      nullif(lower(trim(a.email)),'') as email_key,
      nullif(lower(regexp_replace(trim(a.original_answers->>'website'),
        '^(https?://)?(www\.)?|/+$','','gi')),'') as site_key
    from public.applications a
    where a.id=p_application_id and a.member_id is null and (select private.is_active_steward())
  ), candidates as (
    select 'profile' as kind, m.id, m.name, array_remove(array[
      case when lower(trim(regexp_replace(m.name,'[[:space:]]+',' ','g')))=s.name_key then 'name' end,
      case when lower(regexp_replace(trim(m.website),'^(https?://)?(www\.)?|/+$','','gi'))=s.site_key then 'website' end,
      case when exists (select 1 from public.applications b
        where b.member_id=m.id and lower(trim(b.email))=s.email_key) then 'email' end
    ],null) as reasons
    from source s join public.members m on m.member_type=s.applicant_type
    union all
    select 'application', b.id, b.display_name, array_remove(array[
      case when lower(trim(regexp_replace(b.display_name,'[[:space:]]+',' ','g')))=s.name_key then 'name' end,
      case when lower(trim(b.email))=s.email_key then 'email' end
    ],null)
    from source s join public.applications b on b.id<>s.id and b.applicant_type=s.applicant_type
      and b.member_id is null and b.review_state<>'declined'
  )
  select coalesce(jsonb_agg(to_jsonb(c) order by c.kind desc,c.id),'[]'::jsonb)
    from candidates c where cardinality(c.reasons)>0
$$;
revoke all on function public.application_profile_matches(uuid) from public,anon,authenticated;
grant execute on function public.application_profile_matches(uuid) to authenticated;

-- Recheck the exact set of profiles displayed for this application. A new
-- match since the steward opened the page must be reviewed before creation.
create function private.check_profile_matches(application_id uuid, reviewed jsonb)
returns void language plpgsql security invoker set search_path='' as $$
declare matches jsonb;
begin
  select coalesce(jsonb_agg(item->'id' order by item->>'id'),'[]'::jsonb) into matches
    from jsonb_array_elements(public.application_profile_matches(application_id)) item
    where item->>'kind'='profile';
  if matches<>coalesce(reviewed,'[]'::jsonb) then
    raise sqlstate 'PT409' using message='profile_review_required';
  end if;
end $$;
revoke all on function private.check_profile_matches(uuid,jsonb) from public,anon,authenticated;

-- Keep the review, profile, audit trail and decision email under the same
-- application lock and request identity. Existing decisions are not replayed.
create or replace function private.membership_command(p_request_id uuid,p_command jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  draft_location text; draft_website text; draft_areas text[]; link_change jsonb;
  prior private.membership_requests; a public.applications; m public.members;
  payload jsonb; answer jsonb; snapshot jsonb;
  action text:=p_command->>'action'; reason text:=trim(p_command->>'reason');
  target uuid; email_job uuid; review_event uuid; applicant_message text; rev integer; next_state text; event text; actor text;
  key text; max_length integer; allowed text[]; orgs uuid[]; org uuid;
begin
  if not private.is_active_steward() then raise sqlstate 'PT403' using message='steward_required'; end if;
  if p_request_id is null or jsonb_typeof(p_command) is distinct from 'object'
    or octet_length(p_command::text)>32768
    or jsonb_typeof(p_command->'action') is distinct from 'string'
    or jsonb_typeof(p_command->'reason') is distinct from 'string'
    or reason is null or char_length(reason)<1 or private.utf16_length(p_command->>'reason')>1000
    or action is null or action not in ('review-application','save-profile','link-profile','set-membership-status','set-profile-visibility')
  then raise sqlstate 'PT400' using message='invalid_membership_command'; end if;
  allowed:=case when action='save-profile' then array['action','reason','id','revision','application_id','application_revision','payload']
    when action='review-application' then array['action','reason','id','revision','state','applicant_message']
    when action='link-profile' then array['action','reason','id','revision','member_id']
    else array['action','reason','id','revision','state'] end;
  if (action='review-application' and p_command->>'state'='approved')
    or (action='save-profile' and p_command ? 'application_id') then
    allowed:=array_append(allowed,'reviewed_profile_ids');
  end if;
  if exists(select 1 from jsonb_object_keys(p_command) k where not k=any(allowed)) then
    raise sqlstate 'PT400' using message='invalid_membership_command'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_request_id::text,2));
  select * into prior from private.membership_requests where request_id=p_request_id;
  if found then
    if prior.actor_id<>auth.uid() or prior.command<>p_command then raise sqlstate 'PT409' using message='request_conflict'; end if;
    return prior.result;
  end if;
  -- Serialize the short identity check and write, even across different
  -- applications. Row locks alone cannot prevent simultaneous first drafts.
  if action in ('save-profile','link-profile')
    or (action='review-application' and p_command->>'state'='approved') then
    perform pg_advisory_xact_lock(hashtextextended('membership:profile-identity',2));
  end if;
  actor:=(select email from auth.users where id=auth.uid());
  if action<>'save-profile' or p_command ? 'id' then
    target:=(p_command->>'id')::uuid;
    rev:=(p_command->>'revision')::integer;
    if target is null or jsonb_typeof(p_command->'revision') is distinct from 'number' or rev is null or rev<1 or rev>=2147483647 then
      raise sqlstate 'PT400' using message='invalid_membership_command'; end if;
  end if;
  if action in ('review-application','link-profile') then
    select * into a from public.applications where id=target for update;
    if not found then raise sqlstate 'PT404' using message='application_not_found'; end if;
    if a.revision<>rev then raise sqlstate 'PT409' using message='revision_conflict'; end if;
    if action='review-application' then
      next_state:=p_command->>'state';
      if jsonb_typeof(p_command->'state') is distinct from 'string' or next_state is null or not (
        (a.review_state in ('pending','legacy_active') and next_state in ('approved','declined','changes_requested'))
        or (a.review_state='changes_requested' and next_state in ('approved','declined','pending'))
        or (a.review_state in ('approved','declined','legacy_active') and next_state='pending')
      ) then raise sqlstate 'PT409' using message='invalid_review_transition'; end if;
      if next_state='pending' then
        if p_command ? 'applicant_message' then raise sqlstate 'PT400' using message='invalid_applicant_message'; end if;
      else
        if jsonb_typeof(p_command->'applicant_message') is distinct from 'string'
          or private.utf16_length(p_command->>'applicant_message')>4000 then
          raise sqlstate 'PT400' using message='invalid_applicant_message'; end if;
        applicant_message:=trim(p_command->>'applicant_message');
        if next_state='changes_requested' and char_length(applicant_message)=0 then
          raise sqlstate 'PT400' using message='invalid_applicant_message'; end if;
      end if;
      if next_state='approved' and a.member_id is null then
        perform private.check_profile_matches(a.id,p_command->'reviewed_profile_ids');
        -- Same public-facing fields as the manual draft. Never promote private
        -- narratives, contact details or arbitrary "other" text into a profile.
        if jsonb_typeof(a.original_answers->'location')='string' then
          draft_location:=trim(a.original_answers->>'location');
        end if;
        if jsonb_typeof(a.original_answers->'website')='string' then
          draft_website:=trim(a.original_answers->>'website');
          if draft_website ~* '^[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}(/[^[:space:]]*)?$' then
            draft_website:='https://'||draft_website;
          end if;
        end if;
        draft_areas:=array(
          select title from (values
            (1,'governance-design','Governance design'),
            (2,'community-facilitation','Community facilitation'),
            (3,'knowledge-sharing','Knowledge sharing'),
            (4,'project-development','Project development'),
            (5,'cultural-stewardship','Cultural stewardship'),
            (6,'communications','Communications')
          ) as choices(position,slug,title)
          where case jsonb_typeof(a.original_answers->'contribution-area')
            when 'array' then (a.original_answers->'contribution-area') ? slug
            when 'string' then exists (
              select 1 from unnest(string_to_array(a.original_answers->>'contribution-area',',')) choice
              where replace(lower(trim(choice)),' ','-')=slug
            )
            else false end
          order by position
        );
        insert into public.members(name,member_type,publication_state,membership_status,location,website,contribution_areas)
          values(a.display_name,a.applicant_type,'draft','unconfirmed',
            case when private.utf16_length(draft_location)<=300 then draft_location else '' end,
            case when private.utf16_length(draft_website)<=2048 and draft_website ~* '^https?://[^[:space:]]+$'
              and draft_website !~* '^https?://[^/]*@' then draft_website end,
            draft_areas) returning * into m;
        insert into public.member_events(member_id,actor_id,actor_label,event_type,revision,reason,changes)
          values(m.id,auth.uid(),actor,'profile_created',m.revision,reason,jsonb_build_object(
            'before',null,'after',jsonb_build_object('profile',to_jsonb(m),'organization_ids','[]'::jsonb)));
        link_change:=jsonb_build_object('before',null,'after',m.id);
      end if;
      update public.applications set review_state=next_state,revision=rev+1,
        member_id=coalesce(a.member_id,m.id) where id=a.id;
      event:=case when next_state='pending' then 'reopened' else next_state end;
    else
      if not (p_command ? 'member_id') then raise sqlstate 'PT400' using message='invalid_membership_command'; end if;
      target:=(p_command->>'member_id')::uuid;
      if target is not null then
        select * into m from public.members where id=target;
        if not found or m.member_type<>a.applicant_type then raise sqlstate 'PT400' using message='profile_type_mismatch'; end if;
      end if;
      update public.applications set member_id=target,revision=rev+1 where id=a.id;
      next_state:=a.review_state; event:='profile_linked';
      link_change:=jsonb_build_object('before',a.member_id,'after',target);
    end if;
    insert into public.review_events(application_id,actor_id,actor_label,event_type,reviewed_revision,note,from_state,to_state,resulting_revision,changes,applicant_message)
      values(a.id,auth.uid(),actor,event,rev,reason,a.review_state,next_state,rev+1,link_change,applicant_message) returning id into review_event;
    if action='review-application' then
      -- Claims lock the application before a job, so a later decision cannot
      -- race an unclaimed message. A send already in flight cannot be recalled.
      update private.notification_jobs set status='superseded',updated_at=now()
        where application_id=a.id and channel='decision'
        and (status in ('pending','failed','skipped') or (status='sending' and updated_at<=now()-interval '5 minutes'));
      if next_state<>'pending' then
        insert into private.notification_jobs(application_id,channel,review_event_id,
          decision_state,recipient_name,recipient_email,applicant_message,template_version)
        values(a.id,'decision',review_event,next_state,a.display_name,a.email,applicant_message,1)
        returning id into email_job;
      end if;
    end if;
    answer:=jsonb_build_object('id',a.id,'revision',rev+1);
    if email_job is not null then answer:=answer||jsonb_build_object('notification_id',email_job); end if;
  elsif action='save-profile' then
    payload:=p_command->'payload';
    if jsonb_typeof(payload) is distinct from 'object' then raise sqlstate 'PT400' using message='invalid_profile'; end if;
    if exists(select 1 from jsonb_object_keys(payload) k where k not in
      ('name','member_type','location','summary','vision','website','avatar','focus_areas','contribution_areas','organization_ids'))
    then raise sqlstate 'PT400' using message='invalid_profile'; end if;
    for key,max_length in select * from (values ('name',200),('member_type',20),('location',300),('summary',2000),('vision',5000),('website',2048),('avatar',2048)) v loop
      if jsonb_typeof(payload->key) is distinct from 'string' or private.utf16_length(payload->>key)>max_length then
        raise sqlstate 'PT400' using message='invalid_profile'; end if;
    end loop;
    if char_length(trim(payload->>'name'))<1 or payload->>'member_type' not in ('individual','organization')
      or ((payload->>'website')<>'' and (payload->>'website')!~* '^https?://[^[:space:]]+$')
      or ((payload->>'avatar')<>'' and (payload->>'avatar')!~* '^https?://[^[:space:]]+$')
    then raise sqlstate 'PT400' using message='invalid_profile'; end if;
    foreach key in array array['focus_areas','contribution_areas','organization_ids'] loop
      if jsonb_typeof(payload->key) is distinct from 'array' then raise sqlstate 'PT400' using message='invalid_profile'; end if;
      if jsonb_array_length(payload->key)>20 then raise sqlstate 'PT400' using message='invalid_profile'; end if;
      if exists(select 1 from jsonb_array_elements(payload->key) v where jsonb_typeof(v)<>'string' or char_length(trim(v#>>'{}'))<1
        or (key<>'organization_ids' and private.utf16_length(v#>>'{}')>80))
      then raise sqlstate 'PT400' using message='invalid_profile'; end if;
    end loop;
    orgs:=array(select distinct v::uuid from jsonb_array_elements_text(payload->'organization_ids') t(v) order by 1);
    if (payload->>'member_type'='organization' and cardinality(orgs)>0)
      or exists(select 1 from unnest(orgs) o where not exists(select 1 from public.members x where x.id=o and x.member_type='organization'))
    then raise sqlstate 'PT400' using message='invalid_affiliation'; end if;
    if p_command ? 'application_id' then
      if p_command ? 'id' then raise sqlstate 'PT400' using message='invalid_membership_command'; end if;
      select * into a from public.applications where id=(p_command->>'application_id')::uuid for update;
      if not found then raise sqlstate 'PT404' using message='application_not_found'; end if;
      if jsonb_typeof(p_command->'application_revision') is distinct from 'number' then raise sqlstate 'PT400' using message='invalid_membership_command'; end if;
      if a.revision<>(p_command->>'application_revision')::integer or a.member_id is not null then
        raise sqlstate 'PT409' using message='revision_conflict'; end if;
      if a.applicant_type<>payload->>'member_type' then raise sqlstate 'PT400' using message='profile_type_mismatch'; end if;
      perform private.check_profile_matches(a.id,p_command->'reviewed_profile_ids');
    elsif p_command ? 'application_revision' then raise sqlstate 'PT400' using message='invalid_membership_command';
    end if;
    if p_command ? 'id' then
      select * into m from public.members where id=target for update;
      if not found then raise sqlstate 'PT404' using message='member_not_found'; end if;
      if m.revision<>rev then raise sqlstate 'PT409' using message='revision_conflict'; end if;
      if m.member_type<>payload->>'member_type' then raise sqlstate 'PT400' using message='profile_type_immutable'; end if;
      snapshot:=jsonb_build_object('profile',to_jsonb(m),'organization_ids',(select coalesce(jsonb_agg(organization_id order by organization_id),'[]'::jsonb) from public.affiliations where member_id=m.id));
      event:='profile_updated'; rev:=rev+1;
    else
      if p_command ? 'revision' then raise sqlstate 'PT400' using message='invalid_membership_command'; end if;
      insert into public.members(name,member_type) values(trim(payload->>'name'),payload->>'member_type') returning * into m;
      snapshot:='null'::jsonb; event:='profile_created'; rev:=1;
    end if;
    update public.members set name=trim(payload->>'name'),location=payload->>'location',summary=payload->>'summary',
      vision=payload->>'vision',website=nullif(payload->>'website',''),avatar=nullif(payload->>'avatar',''),
      focus_areas=array(select jsonb_array_elements_text(payload->'focus_areas')),
      contribution_areas=array(select jsonb_array_elements_text(payload->'contribution_areas')),
      revision=rev,updated_at=now() where id=m.id returning * into m;
    delete from public.affiliations where member_id=m.id;
    foreach org in array orgs loop insert into public.affiliations values(m.id,org); end loop;
    insert into public.member_events(member_id,actor_id,actor_label,event_type,revision,reason,changes)
      values(m.id,auth.uid(),actor,event,rev,reason,jsonb_build_object('before',snapshot,'after',jsonb_build_object('profile',to_jsonb(m),'organization_ids',to_jsonb(orgs))));
    if a.id is not null then
      update public.applications set member_id=m.id,revision=revision+1 where id=a.id;
      insert into public.review_events(application_id,actor_id,actor_label,event_type,reviewed_revision,note,from_state,to_state,resulting_revision,changes)
        values(a.id,auth.uid(),actor,'profile_linked',a.revision,reason,a.review_state,a.review_state,a.revision+1,jsonb_build_object('before',a.member_id,'after',m.id));
    end if;
    answer:=jsonb_build_object('id',m.id,'revision',rev);
  else
    select * into m from public.members where id=target for update;
    if not found then raise sqlstate 'PT404' using message='member_not_found'; end if;
    if m.revision<>rev then raise sqlstate 'PT409' using message='revision_conflict'; end if;
    next_state:=p_command->>'state';
    if jsonb_typeof(p_command->'state') is distinct from 'string' or next_state is null then raise sqlstate 'PT400' using message='invalid_membership_command'; end if;
    if action='set-membership-status' then
      if next_state not in ('unconfirmed','active','paused','ended') then raise sqlstate 'PT400' using message='invalid_membership_command'; end if;
      snapshot:=to_jsonb(m.membership_status); event:='membership_changed';
      update public.members set membership_status=next_state,revision=rev+1,updated_at=now() where id=m.id;
    else
      if next_state not in ('draft','published','hidden') then raise sqlstate 'PT400' using message='invalid_membership_command'; end if;
      snapshot:=to_jsonb(m.publication_state); event:='visibility_changed';
      update public.members set publication_state=next_state,revision=rev+1,updated_at=now() where id=m.id;
    end if;
    insert into public.member_events(member_id,actor_id,actor_label,event_type,revision,reason,changes)
      values(m.id,auth.uid(),actor,event,rev+1,reason,jsonb_build_object('before',snapshot,'after',next_state));
    answer:=jsonb_build_object('id',m.id,'revision',rev+1);
  end if;
  insert into private.membership_requests(request_id,actor_id,command,result) values(p_request_id,auth.uid(),p_command,answer);
  return answer;
exception when invalid_text_representation or numeric_value_out_of_range then
  raise sqlstate 'PT400' using message='invalid_membership_command';
end $$;
