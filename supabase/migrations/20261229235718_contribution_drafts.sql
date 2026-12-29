-- The public view and anonymous column grants deliberately exclude this field.
-- One shared steward draft per contribution. Revision checks cover both versions.
alter table public.contributions add column draft_payload jsonb;
revoke select(draft_payload) on public.contributions from public, anon;
alter table public.content_events drop constraint content_events_action_check,
  add constraint content_events_action_check check (action in
    ('created','updated','hidden','restored','draft_saved','published'));

create function private.write_contribution(p_id uuid,p_revision integer,p_payload jsonb,p_request_id uuid,p_mode text)
returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare has_draft boolean; old_state text; credits uuid[]; cid uuid; rev integer; mid uuid; prior private.content_requests; command jsonb; answer jsonb; begin
  if auth.uid() is null or not private.is_active_steward() then raise sqlstate 'PT403' using message='steward_required'; end if;
  if p_request_id is null then raise sqlstate 'PT400' using message='invalid_request_id'; end if;
  command:=jsonb_build_object('id',p_id,'revision',p_revision,'payload',p_payload);
  if p_mode<>'legacy' then command:=command || jsonb_build_object('mode',p_mode); end if;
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
    insert into public.contributions(title,publication_state) values(trim(p_payload->>'title'),case when p_mode='draft' then 'draft' else 'published' end) returning id,revision into cid,rev;
  else
    select id,revision,publication_state,draft_payload is not null into cid,rev,old_state,has_draft from public.contributions where id=p_id for update;
    if not found then raise sqlstate 'PT404' using message='content_not_found'; end if;
    if p_revision is null or rev<>p_revision then raise sqlstate 'PT409' using message='revision_conflict'; end if;
    -- An old tab can have a fresh revision while lacking the draft editor.
    if p_mode='legacy' and (old_state='draft' or has_draft) then
      raise sqlstate 'PT409' using message='revision_conflict';
    end if;
    rev:=rev+1;
  end if;
  -- No live fields or credited members change on a private save.
  if p_mode='draft' then
    if exists (
      select 1 from jsonb_array_elements_text(p_payload->'contributor_ids') as c(id)
      where not exists (select 1 from public.members m where m.id=c.id::uuid)
    ) then raise sqlstate 'PT400' using message='invalid_contributor'; end if;
    update public.contributions set draft_payload=p_payload,
      title=case when publication_state='draft' then trim(p_payload->>'title') else title end,
      revision=rev,updated_at=now() where id=cid;
  else
    update public.contributions set draft_payload=null,title=trim(p_payload->>'title'),description=coalesce(p_payload->>'description',''),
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
    -- Replace links before publishing, so the onboarding trigger only sees final credits.
    if old_state='draft' then
      update public.contributions set publication_state='published' where id=cid;
    end if;
  end if;
  insert into public.content_events(contribution_id,actor_id,actor_label,action,revision)
    values(cid,auth.uid(),(select email from auth.users where id=auth.uid()),case when p_mode='draft' then 'draft_saved' when old_state='draft' then 'published' when p_id is null then 'created' else 'updated' end,rev);
  answer:=jsonb_build_object('id',cid,'revision',rev);
  insert into private.content_requests values(p_request_id,auth.uid(),command,answer);
  return answer;
end $$;

revoke all on function private.write_contribution(uuid,integer,jsonb,uuid,text) from public, anon, authenticated;

create or replace function private.save_contribution(p_id uuid,p_revision integer,p_payload jsonb,p_request_id uuid)
returns jsonb language sql security definer set search_path = pg_catalog, pg_temp as $$
  select private.write_contribution(p_id,p_revision,p_payload,p_request_id,'legacy');
$$;

-- Separate endpoint: an older database cannot silently publish a draft request.
create function private.save_contribution_draft(p_id uuid,p_revision integer,p_payload jsonb,p_request_id uuid)
returns jsonb language sql security definer set search_path = pg_catalog, pg_temp as $$
  select private.write_contribution(p_id,p_revision,p_payload,p_request_id,'draft');
$$;
create function public.save_contribution_draft(p_id uuid,p_revision integer,p_payload jsonb,p_request_id uuid)
returns jsonb language sql security invoker set search_path = pg_catalog, pg_temp as $$
  select private.save_contribution_draft(p_id,p_revision,p_payload,p_request_id);
$$;
revoke all on function private.save_contribution_draft(uuid,integer,jsonb,uuid),
  public.save_contribution_draft(uuid,integer,jsonb,uuid) from public, anon, authenticated;
grant execute on function private.save_contribution_draft(uuid,integer,jsonb,uuid),
  public.save_contribution_draft(uuid,integer,jsonb,uuid) to authenticated;

create function private.publish_contribution(p_id uuid,p_revision integer,p_payload jsonb,p_request_id uuid)
returns jsonb language sql security definer set search_path = pg_catalog, pg_temp as $$
  select private.write_contribution(p_id,p_revision,p_payload,p_request_id,'publish');
$$;
create function public.publish_contribution(p_id uuid,p_revision integer,p_payload jsonb,p_request_id uuid)
returns jsonb language sql security invoker set search_path = pg_catalog, pg_temp as $$
  select private.publish_contribution(p_id,p_revision,p_payload,p_request_id);
$$;
revoke all on function private.publish_contribution(uuid,integer,jsonb,uuid),
  public.publish_contribution(uuid,integer,jsonb,uuid) from public, anon, authenticated;
grant execute on function private.publish_contribution(uuid,integer,jsonb,uuid),
  public.publish_contribution(uuid,integer,jsonb,uuid) to authenticated;

-- Moderation only hides and restores existing publications.
create or replace function private.moderate_content(p_resource text,p_id uuid,p_revision integer,p_state text,p_reason text)
returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare old_state text; rev integer; begin
  if auth.uid() is null or not private.is_active_steward() then raise sqlstate 'PT403' using message='steward_required'; end if;
  if p_resource is null or p_state is null or p_resource not in ('seeds','contributions') or p_state not in ('published','hidden')
    or p_reason is null or char_length(trim(p_reason)) not between 1 and 1000 or p_revision is null then
    raise sqlstate 'PT400' using message='invalid_moderation'; end if;
  if p_resource='seeds' then
    select publication_state,revision into old_state,rev from public.seeds where id=p_id for update;
  else
    select publication_state,revision into old_state,rev from public.contributions where id=p_id for update;
  end if;
  if not found then raise sqlstate 'PT404' using message='content_not_found'; end if;
  if rev<>p_revision then raise sqlstate 'PT409' using message='revision_conflict'; end if;
  if old_state='draft' then raise sqlstate 'PT400' using message='invalid_moderation'; end if;
  if old_state=p_state then return jsonb_build_object('id',p_id,'revision',rev,'publication_state',p_state); end if;
  if p_resource='seeds' then
    update public.seeds set publication_state=p_state,revision=rev+1,updated_at=now() where id=p_id;
  else
    update public.contributions set publication_state=p_state,revision=rev+1,updated_at=now() where id=p_id;
  end if;
  insert into public.content_events(seed_id,contribution_id,actor_id,actor_label,action,revision,reason)
    values(case when p_resource='seeds' then p_id end,case when p_resource='contributions' then p_id end,
      auth.uid(),(select email from auth.users where id=auth.uid()),case when p_state='hidden' then 'hidden' else 'restored' end,rev+1,trim(p_reason));
  return jsonb_build_object('id',p_id,'revision',rev+1,'publication_state',p_state);
end $$;
