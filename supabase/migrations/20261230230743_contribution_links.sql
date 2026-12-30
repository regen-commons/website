-- Ordered public resources. Only an explicit publication replaces the live array.
alter table public.contributions add column links jsonb not null default '[]'::jsonb;
grant select (links) on public.contributions to anon;

create or replace view public.website_contributions with (security_invoker=true) as
select coalesce(c.source_notion_id,c.id::text) id,c.title,coalesce(c.contribution_type,'') type,
  coalesce(c.stage,'') stage,'Active'::text status,c.description,c.capital_forms as "capitalForm",
  coalesce(c.tier,'') tier,coalesce(c.terms,'') terms,coalesce(c.license,'') license,c.tags,
  coalesce(c.contributed_at::text,'') as "dateContributed",
  coalesce((select jsonb_agg(jsonb_build_object('id',coalesce(m.source_notion_id,m.id::text),'name',m.name) order by m.id)
    from public.contribution_members cm join public.members m on m.id=cm.member_id
    where cm.contribution_id=c.id and m.publication_state='published'),'[]'::jsonb) contributors, c.links
from public.contributions c where c.publication_state='published';

create or replace function private.write_contribution(p_id uuid,p_revision integer,p_payload jsonb,p_request_id uuid,p_mode text)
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
  if p_payload ? 'links' then
    if jsonb_typeof(p_payload->'links') is distinct from 'array' then
      raise sqlstate 'PT400' using message='invalid_contribution';
    end if;
    if jsonb_array_length(p_payload->'links') > 20 or exists (
      select from jsonb_array_elements(p_payload->'links') e
      where jsonb_typeof(e->'label') is distinct from 'string'
         or jsonb_typeof(e->'url') is distinct from 'string'
         or length(trim(e->>'label')) not between 1 and 80
         or length(e->>'url') > 2048
         or e->>'url' !~* '^https?://[^[:space:]/?#@\\]+([/?#][^[:space:]\\]*)?$'
         or jsonb_build_object('label', e->'label', 'url', e->'url') <> e
    ) or exists (
      select from jsonb_array_elements(p_payload->'links') e group by e->>'url' having count(*) > 1
    ) then raise sqlstate 'PT400' using message='invalid_contribution'; end if;
  end if;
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
    -- Require a link-aware editor for records with links, including a pending draft.
    if not (p_payload ? 'links') and exists (
      select 1 from public.contributions where id=cid
      and (links <> '[]'::jsonb or jsonb_array_length(draft_payload->'links') > 0)
    ) then raise sqlstate 'PT409' using message='revision_conflict'; end if;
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
      links=coalesce(p_payload->'links',links),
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
