-- A scheduled message stores a rule. Only the first due worker freezes addresses.
alter table private.steward_roles add column can_send_mail boolean not null default false;
create table private.council_mail (
  id uuid primary key, author uuid not null, subject text not null, body text not null,
  state text not null default 'draft' check(state in ('draft','scheduled','sending','accepted','cancelled','failed')),
  revision integer not null default 1, send_at timestamptz, created_at timestamptz not null default now(),
  test boolean not null default false, excluded uuid[] not null default '{}',
  recipients text[], accepted uuid[] not null default '{}', lease uuid, retry_at timestamptz,
  attempts integer not null default 0
);
create table private.mail_opt_out (email text primary key check(email=lower(trim(email))));
create table private.mail_clock (singleton boolean primary key default true check(singleton), tick timestamptz);
alter table private.council_mail enable row level security;
alter table private.mail_opt_out enable row level security;
alter table private.mail_clock enable row level security;
revoke all on private.council_mail,private.mail_opt_out,private.mail_clock from public,anon,authenticated;

create function private.mail_audience() returns table(id uuid, name text, address text)
language sql stable set search_path='' as $$
  select distinct on (lower(trim(a.email))) a.id,a.display_name,lower(trim(a.email))
  from public.applications a left join public.members m on m.id=a.member_id
  where a.applicant_type='individual' and a.review_state in ('approved','legacy_active')
    and (a.member_id is null or (m.member_type='individual' and m.membership_status in ('active','unconfirmed')))
    and trim(a.email) ~ '^[^[:space:]@,;<>]+@[^[:space:]@,;<>]+[.][^[:space:]@,;<>]+$'
    and not exists(select from private.mail_opt_out o where o.email=lower(trim(a.email)))
    and not exists(select from private.council_mail c join private.email_delivery_outcomes d
      on d.provider_message_id=any(c.accepted) and d.outcome='bounced'
      where c.recipients[array_position(c.accepted,d.provider_message_id)]=lower(trim(a.email)))
    and not exists(select from private.notification_jobs j join private.email_delivery_outcomes d
      on d.provider_message_id=j.provider_message_id and d.outcome='bounced'
      join public.applications original on original.id=j.application_id
      where j.channel in ('decision','receipt')
        and lower(trim(coalesce(j.recipient_email,original.email)))=lower(trim(a.email)))
    and not exists(select from public.applications sibling join public.members linked
      on linked.id=sibling.member_id where sibling.applicant_type='individual'
      and lower(trim(sibling.email))=lower(trim(a.email)) and linked.membership_status in ('paused','ended'))
  order by lower(trim(a.email)),a.submitted_at desc,a.id
$$;
revoke all on function private.mail_audience() from public,anon,authenticated;

-- Map exclusions back to the current application for the same mailbox.
-- Preserve the original ID when an address leaves the audience temporarily.
create function private.mail_exclusions(ids uuid[]) returns uuid[]
language sql stable set search_path='' as $$
  select array(select distinct coalesce(current_recipient.id,original.id)
    from public.applications original left join private.mail_audience() current_recipient
      on current_recipient.address=lower(trim(original.email))
    where original.id=any(ids))
$$;
revoke all on function private.mail_exclusions(uuid[]) from public,anon,authenticated;

create function private.council_messages(p jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare op text:=p->>'op'; key_id uuid:=(p->>'id')::uuid; previous private.council_mail;
  delivery timestamptz; omitted uuid[]; ready boolean; title text:=trim(p->>'subject'); content text:=trim(p->>'body');
begin
  if not private.is_active_steward() or not exists(select from private.steward_roles
      where user_id=auth.uid() and can_send_mail) then
    raise sqlstate 'PT403' using message='mail_permission_required';
  end if;
  ready:=exists(select from private.mail_clock where tick>now()-interval '5 minutes');
  if op='list' then
    return jsonb_build_object('ready',ready,'audience',coalesce((select jsonb_agg(jsonb_build_object(
      'id',id,'name',name) order by name,id) from private.mail_audience()),'[]'),
      'items',coalesce((select jsonb_agg(to_jsonb(t) order by t.created_at desc) from (
        select c.id,c.subject,c.body,c.revision,c.state,c.send_at,c.created_at,c.test,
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
  if coalesce(length(title),0) not between 1 and 160 or title ~ '[[:cntrl:]]'
    or coalesce(length(content),0) not between 1 and 6000 or content !~ '[^[:space:]]'
    or jsonb_array_length(p->'excluded')>500 then raise sqlstate 'PT400' using message='invalid_mail'; end if;
  omitted:=array(select jsonb_array_elements_text(p->'excluded')::uuid);
  if op in ('schedule','test') then
    if not ready then raise sqlstate 'PT409' using message='mail_offline'; end if;
    if op='test' then delivery:=now();
    else
      delivery:=(p->>'send_at')::timestamptz;
      if delivery is null or not isfinite(delivery) or delivery<=now() then raise sqlstate 'PT400' using message='invalid_mail'; end if;
    end if;
  end if;
  if previous.id is null then
    if (p->>'revision')::integer is distinct from 0 then raise sqlstate 'PT409' using message='revision_conflict'; end if;
    insert into private.council_mail(id,author,subject,body,state,send_at,test,excluded)
    values(key_id,auth.uid(),title,content,case when op='draft' then 'draft' else 'scheduled' end,delivery,op='test',omitted);
  else
    update private.council_mail set subject=title,body=content,excluded=omitted,
      state=case when op='draft' then 'draft' else 'scheduled' end,send_at=delivery,revision=revision+1 where id=key_id;
  end if;
  return '{"ok":true}';
end $$;
create function public.council_messages(p jsonb) returns jsonb language sql security invoker set search_path=''
as $$ select private.council_messages(p) $$;
revoke all on function private.council_messages(jsonb),public.council_messages(jsonb) from public,anon;
grant execute on function private.council_messages(jsonb),public.council_messages(jsonb) to authenticated;

-- One immutable, ordered Resend batch per lease. A lost response reuses its key.
create function private.council_dispatch(p_secret text,p_lease uuid,p_ids uuid[]) returns jsonb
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
    else c.recipients:=array(select address from private.mail_audience() where not(id=any(private.mail_exclusions(c.excluded))) order by address);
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
create function public.council_dispatch(p_secret text,p_lease uuid,p_ids uuid[]) returns jsonb
language sql security invoker set search_path='' as $$ select private.council_dispatch(p_secret,p_lease,p_ids) $$;
revoke all on function private.council_dispatch(text,uuid,uuid[]),public.council_dispatch(text,uuid,uuid[]) from public,anon,authenticated;
grant execute on function private.council_dispatch(text,uuid,uuid[]),public.council_dispatch(text,uuid,uuid[]) to anon;
