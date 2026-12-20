-- A date means a steward recorded the step. Existing profiles start unchecked.
-- The explicit public member projection and anonymous column grants stay unchanged.
alter table public.members
  add column welcomed_at timestamptz,
  add column profile_reviewed_at timestamptz,
  add column first_contribution_at timestamptz;

alter table public.member_events drop constraint member_events_event_type_check,
  add constraint member_events_event_type_check check (event_type in (
    'profile_created','profile_updated','membership_changed','visibility_changed','onboarding_changed'
  ));

-- Use the same request ledger, lock order and member revision as profile edits.
-- The only inputs to this command are the complete set of three checkboxes.
create function private.set_member_onboarding(p_request_id uuid, p_command jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  prior private.membership_requests;
  m public.members;
  change public.member_events;
  previous jsonb;
  recorded jsonb;
  answer jsonb;
  rev integer;
  stamp timestamptz;
begin
  if not private.is_active_steward() then
    raise sqlstate 'PT403' using message='steward_required';
  end if;
  if p_request_id is null or jsonb_typeof(p_command) is distinct from 'object'
    or octet_length(p_command::text)>1024
    or p_command->>'action' is distinct from 'set-onboarding'
    or jsonb_typeof(p_command->'id') is distinct from 'string'
    or jsonb_typeof(p_command->'revision') is distinct from 'number'
    or jsonb_typeof(p_command->'welcomed') is distinct from 'boolean'
    or jsonb_typeof(p_command->'profile_reviewed') is distinct from 'boolean'
    or jsonb_typeof(p_command->'first_contribution') is distinct from 'boolean'
    or p_command - array['action','id','revision','welcomed','profile_reviewed','first_contribution'] <> '{}'::jsonb
  then raise sqlstate 'PT400' using message='invalid_membership_command'; end if;
  rev:=(p_command->>'revision')::integer;
  if rev<1 or rev>=2147483647 then
    raise sqlstate 'PT400' using message='invalid_membership_command';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(p_request_id::text,2));
  select * into prior from private.membership_requests where request_id=p_request_id;
  if found then
    if prior.actor_id<>auth.uid() or prior.command<>p_command then
      raise sqlstate 'PT409' using message='request_conflict';
    end if;
    return prior.result;
  end if;

  select * into m from public.members where id=(p_command->>'id')::uuid for update;
  if not found then raise sqlstate 'PT404' using message='member_not_found'; end if;
  if m.revision<>rev then raise sqlstate 'PT409' using message='revision_conflict'; end if;
  previous:=jsonb_build_object('welcomed_at',m.welcomed_at,
    'profile_reviewed_at',m.profile_reviewed_at,'first_contribution_at',m.first_contribution_at);
  stamp:=clock_timestamp();
  update public.members set
    welcomed_at=case when (p_command->>'welcomed')::boolean then coalesce(welcomed_at,stamp) end,
    profile_reviewed_at=case when (p_command->>'profile_reviewed')::boolean then coalesce(profile_reviewed_at,stamp) end,
    first_contribution_at=case when (p_command->>'first_contribution')::boolean then coalesce(first_contribution_at,stamp) end,
    updated_at=stamp,revision=rev+1
  where id=m.id and (
    (welcomed_at is not null)<>(p_command->>'welcomed')::boolean or
    (profile_reviewed_at is not null)<>(p_command->>'profile_reviewed')::boolean or
    (first_contribution_at is not null)<>(p_command->>'first_contribution')::boolean
  ) returning * into m;
  if not found then raise sqlstate 'PT400' using message='onboarding_unchanged'; end if;

  recorded:=jsonb_build_object('welcomed_at',m.welcomed_at,
    'profile_reviewed_at',m.profile_reviewed_at,'first_contribution_at',m.first_contribution_at);
  insert into public.member_events(member_id,actor_id,actor_label,event_type,revision,reason,changes,created_at)
  values(m.id,auth.uid(),(select email from auth.users where id=auth.uid()),'onboarding_changed',
    m.revision,'Updated the onboarding checklist.',jsonb_build_object('before',previous,'after',recorded),stamp)
  returning * into change;
  answer:=jsonb_build_object('id',m.id,'revision',m.revision,'event',to_jsonb(change)-'actor_id'-'member_id');
  insert into private.membership_requests(request_id,actor_id,command,result)
    values(p_request_id,auth.uid(),p_command,answer);
  return answer;
exception when invalid_text_representation or numeric_value_out_of_range then
  raise sqlstate 'PT400' using message='invalid_membership_command';
end $$;

create function public.set_member_onboarding(p_request_id uuid, p_command jsonb)
returns jsonb language sql security invoker set search_path='' as $$
  select private.set_member_onboarding(p_request_id,p_command);
$$;
revoke all on function private.set_member_onboarding(uuid,jsonb),public.set_member_onboarding(uuid,jsonb)
  from public,anon,authenticated;
grant execute on function private.set_member_onboarding(uuid,jsonb),public.set_member_onboarding(uuid,jsonb)
  to authenticated;
