-- Keep the filter as a rule until the first dispatch lease freezes recipients.
alter table private.council_mail add column audience_filter text not null default 'all'
  check (audience_filter in ('all','incomplete','welcomed','profile_reviewed','first_contribution'));

-- Apply the existing eligibility, suppression and mailbox deduplication rules
-- first. Missing or ambiguous profiles have no reliable checklist to target.
create function private.mail_targets() returns table(id uuid,name text,address text,filters text[])
language sql stable security invoker set search_path='' as $$
  select a.id,a.name,a.address,
    case when m.id is null or exists (
      select 1 from public.applications other
      where other.id<>a.id and other.applicant_type='individual'
        and other.review_state in ('approved','legacy_active')
        and lower(trim(other.email))=a.address and other.member_id is distinct from m.id
    ) then array['all'] else array_remove(array[
      'all',
      case when m.welcomed_at is null or m.profile_reviewed_at is null or m.first_contribution_at is null then 'incomplete' end,
      case when m.welcomed_at is null then 'welcomed' end,
      case when m.profile_reviewed_at is null then 'profile_reviewed' end,
      case when m.first_contribution_at is null then 'first_contribution' end
    ],null) end
  from private.mail_audience() a
  join public.applications applicant on applicant.id=a.id
  left join public.members m on m.id=applicant.member_id
$$;
revoke all on function private.mail_targets() from public,anon,authenticated;

create or replace function private.council_messages(p jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare op text:=p->>'op'; key_id uuid:=(p->>'id')::uuid; previous private.council_mail;
  target text:=coalesce(p->>'audience_filter','all'); delivery timestamptz; omitted uuid[]; ready boolean; title text:=trim(p->>'subject'); content text:=trim(p->>'body');
begin
  if not private.is_active_steward() or not exists(select from private.steward_roles
      where user_id=auth.uid() and can_send_mail) then
    raise sqlstate 'PT403' using message='mail_permission_required';
  end if;
  ready:=exists(select from private.mail_clock where tick>now()-interval '5 minutes');
  if op='list' then
    return jsonb_build_object('ready',ready,'audience',coalesce((select jsonb_agg(jsonb_build_object(
      'id',id,'name',name,'filters',filters) order by name,id) from private.mail_targets()),'[]'),
      'items',coalesce((select jsonb_agg(to_jsonb(t) order by t.created_at desc) from (
        select c.id,c.audience_filter,c.subject,c.body,c.revision,c.state,c.send_at,c.created_at,c.test,
          case when c.state in ('draft','scheduled') and cardinality(c.excluded)>0
            then private.mail_exclusions(c.excluded) else c.excluded end excluded,
          cardinality(c.recipients) total,cardinality(c.accepted) accepted,
          (select count(*) from private.email_delivery_outcomes d where d.provider_message_id=any(c.accepted) and outcome='delivered') delivered,
          (select count(*) from private.email_delivery_outcomes d where d.provider_message_id=any(c.accepted) and outcome='bounced') bounced
        from private.council_mail c where c.author=auth.uid()
        and (c.state in ('draft','scheduled','sending') or c.id in (
          select recent.id from private.council_mail recent where recent.author=auth.uid()
          and recent.state in ('accepted','cancelled','failed') order by recent.created_at desc limit 100))
      ) t),'[]'));
  end if;
  if key_id is null or op is null or op not in ('draft','schedule','cancel','test') then
    raise sqlstate 'PT400' using message='invalid_mail';
  end if;
  select * into previous from private.council_mail where id=key_id for update;
  if found and (previous.author<>auth.uid() or previous.state not in ('draft','scheduled')
    or previous.test or previous.revision is distinct from (p->>'revision')::integer or op='test') then
    raise sqlstate 'PT409' using message='revision_conflict';
  end if;
  if op='cancel' then
    if previous.state is distinct from 'scheduled' then raise sqlstate 'PT409' using message='revision_conflict'; end if;
    update private.council_mail set state='cancelled',revision=revision+1 where id=key_id;
    return '{"ok":true}';
  end if;
  if target not in ('all','incomplete','welcomed','profile_reviewed','first_contribution')
    or (p ? 'audience_filter' and jsonb_typeof(p->'audience_filter') is distinct from 'string')
    or (previous.audience_filter<>'all' and not (p ? 'audience_filter'))
  then raise sqlstate 'PT400' using message='invalid_mail_filter'; end if;
  if coalesce(length(title),0) not between 1 and 160 or title ~ '[[:cntrl:]]'
    or coalesce(length(content),0) not between 1 and 6000 or content !~ '[^[:space:]]'
    or jsonb_array_length(p->'excluded')>500 then raise sqlstate 'PT400' using message='invalid_mail'; end if;
  omitted:=array(select jsonb_array_elements_text(p->'excluded')::uuid);
  if op in ('schedule','test') then
    if not ready then raise sqlstate 'PT409' using message='mail_offline'; end if;
    if op='test' then delivery:=now();
    else
      if target<>'all' and not exists(
        select 1 from private.mail_targets() t where target=any(t.filters)
          and not(t.id=any(private.mail_exclusions(omitted)))
      ) then raise sqlstate 'PT409' using message='mail_no_recipients'; end if;
      delivery:=(p->>'send_at')::timestamptz;
      if delivery is null or not isfinite(delivery) or delivery<=now() then raise sqlstate 'PT400' using message='invalid_mail'; end if;
    end if;
  end if;
  if previous.id is null then
    if (p->>'revision')::integer is distinct from 0 then raise sqlstate 'PT409' using message='revision_conflict'; end if;
    insert into private.council_mail(id,author,subject,body,state,send_at,test,excluded,audience_filter)
    values(key_id,auth.uid(),title,content,case when op='draft' then 'draft' else 'scheduled' end,delivery,op='test',omitted,target);
  else
    update private.council_mail set subject=title,body=content,excluded=omitted,audience_filter=target,
      state=case when op='draft' then 'draft' else 'scheduled' end,send_at=delivery,revision=revision+1 where id=key_id;
  end if;
  return '{"ok":true}';
end $$;

create or replace function private.council_dispatch(p_secret text,p_lease uuid,p_ids uuid[]) returns jsonb
language plpgsql security definer set search_path='' as $$
declare c private.council_mail; start_at integer; batch text[];
begin
  if p_secret is null or not exists(select from private.intake_settings
    where secret_sha256=encode(sha256(convert_to(p_secret,'UTF8')),'hex')) then
    raise sqlstate 'PT403' using message='intake_credential_required';
  end if;
  if p_lease is not null then
    select * into c from private.council_mail where lease=p_lease and state='sending' for update;
    if not found or cardinality(p_ids) is distinct from least(100,cardinality(c.recipients)-cardinality(c.accepted))
      or array_position(p_ids,null) is not null then raise sqlstate 'PT409' using message='notification_changed'; end if;
    update private.council_mail set accepted=accepted||p_ids,attempts=0,lease=null,retry_at=now(),
      state=case when cardinality(accepted||p_ids)=cardinality(recipients) then 'accepted' else 'sending' end where id=c.id;
    return '{"ok":true}';
  end if;
  insert into private.mail_clock(tick) values(now()) on conflict(singleton) do update set tick=now();
  select * into c from private.council_mail where state in ('scheduled','sending')
    and send_at<=now() and coalesce(retry_at,send_at)<=now() order by send_at,id limit 1 for update skip locked;
  if not found then return null; end if;
  if c.attempts>=3 or c.send_at<now()-interval '1 hour' or not exists(
    select from private.steward_roles where user_id=c.author and active and can_send_mail) then
    update private.council_mail set state='failed',lease=null where id=c.id;
    return null;
  end if;
  if c.recipients is null then
    if c.test then c.recipients:=array(select email from auth.users where id=c.author and email_confirmed_at is not null and email is not null);
    else c.recipients:=array(select address from private.mail_targets() where c.audience_filter=any(filters)
      and not(id=any(private.mail_exclusions(c.excluded))) order by address);
    end if;
    if cardinality(c.recipients)=0 then
      update private.council_mail set state='failed',recipients='{}' where id=c.id;
      return null;
    end if;
  end if;
  start_at:=cardinality(c.accepted)+1;
  batch:=c.recipients[start_at:start_at+99];
  c.lease:=gen_random_uuid();
  update private.council_mail set recipients=c.recipients,lease=c.lease,state='sending',
    attempts=attempts+1,retry_at=now()+interval '2 minutes' where id=c.id;
  return jsonb_build_object('key',c.id::text||'-'||start_at,'lease',c.lease,'addresses',batch,
    'subject',case when c.test then '[Test] ' else '' end||c.subject,'body',c.body);
end $$;
