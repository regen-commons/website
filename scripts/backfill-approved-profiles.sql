-- One-time data repair for approvals recorded before automatic draft creation.
-- Run as an authorized database operator. No schema changes, no email jobs.
-- Skip conflicts for council review. Do not infer a link or undo an unlink.
do $backfill$
declare
  a public.applications;
  m public.members;
  draft_location text;
  draft_website text;
  draft_areas text[];
  created integer := 0;
begin
  -- Fail immediately if a writer is active. Prevent a new profile or decision
  -- from arriving between the duplicate check and the application update.
  lock table public.applications, public.members in share row exclusive mode nowait;
  for a in
    with candidates as (
      select x.*,
        lower(trim(regexp_replace(x.display_name,'[[:space:]]+',' ','g'))) as name_key,
        nullif(lower(trim(x.email)),'') as email_key,
        nullif(lower(regexp_replace(trim(x.original_answers->>'website'),
          '^(https?://)?(www\.)?|/+$','','gi')),'') as site_key
      from public.applications x
      where x.review_state='approved' and x.member_id is null
    )
    select x.* from public.applications x join candidates c on c.id=x.id
    where c.name_key<>''
      and exists (select 1 from public.review_events e where e.application_id=c.id
        and e.event_type='approved' and e.resulting_revision=c.revision)
      and not exists (select 1 from public.review_events e where e.application_id=c.id
        and (e.event_type='profile_linked' or e.changes->>'after' is not null))
      and not exists (select 1 from candidates b where b.id<>c.id
        and (b.name_key=c.name_key or b.email_key=c.email_key or b.site_key=c.site_key))
      and not exists (select 1 from public.applications b where b.member_id is not null
        and lower(trim(b.email))=c.email_key)
      and not exists (select 1 from public.members p where
        p.source_notion_id=c.source_notion_id
        or lower(trim(regexp_replace(p.name,'[[:space:]]+',' ','g')))=c.name_key
        or lower(regexp_replace(trim(p.website),'^(https?://)?(www\.)?|/+$','','gi'))=c.site_key)
  loop
    draft_location:=null;
    draft_website:=null;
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
    update public.applications set member_id=m.id,revision=revision+1
      where id=a.id and revision=a.revision and member_id is null and review_state='approved';
    if not found then raise exception 'Application changed during backfill'; end if;

    -- A system repair has no signed-in steward. Keep the creation and link in
    -- one review event, without attributing a new action to the original reviewer.
    insert into public.review_events(application_id,actor_label,event_type,reviewed_revision,
      note,from_state,to_state,resulting_revision,changes)
    values(a.id,'Profile backfill','profile_linked',a.revision,
      'Created and linked a private draft for an existing approval.',
      'approved','approved',a.revision+1,
      jsonb_build_object('before',null,'after',m.id,'created_draft',true));
    created:=created+1;
  end loop;
  raise notice 'Private drafts created and linked: %',created;
end $backfill$;
