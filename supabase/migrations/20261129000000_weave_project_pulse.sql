-- Candidate for the website migration owner, after weave-retire-private-data. Not applied anywhere.
-- D50 (the user, 28 November 2026): a weekly update (pulse) belongs to a linked project with listings currently
-- published, and it is built only from public data.
-- - Only someone who can publish for the project subscribes: the Certified DID that owns a personal project's
--   repository, or an editor or admin with a Weave grant for a group project. The address is typed and confirmed
--   through a link that expires after 24 hours; it is never read from Certified, the session or the account. It
--   is used only for pulses and deleted on unsubscribe, when its confirmation lapses, when its subscriber can no
--   longer publish for the project, and with the project link or the account. A group subscriber's authority is
--   checked against Certified whenever they open the project in Weave; one not checked for 90 days lapses, so a
--   person removed from the group in Certified stops getting the update even if they never come back.
-- - Platform never sees a token. The API sends a random confirmation token, and derives the unsubscribe and
--   "still accurate" tokens from a key Platform does not hold; only their SHA-256 digests are stored here.
-- - "Still accurate" records when the project confirmed the listings that were in a pulse and are unchanged since.
--   It never publishes, edits or withdraws anything: a listing nobody confirms stays public (D49).
-- The workspace runtime subscribes and follows the links in the emails. A dedicated server login inherits
-- weave_pulse_job for the daily run, which composes due pulses, sends them and prunes; provision it outside SQL,
-- as for the index job. Neither role reads the other's functions.
do $$
begin
  if to_regclass('weave_workspace.support_listings') is null
    or to_regprocedure('private.weave_current_support_listings(text)') is null
    or to_regprocedure('private.weave_listing_shortlist(uuid)') is null
    or to_regprocedure('weave.save_initiative(uuid,integer,uuid,jsonb)') is not null then
    raise exception 'weave-matching-published-listings and weave-retire-private-data must be installed first';
  end if;
  if not exists(select from pg_catalog.pg_roles where rolname = 'weave_pulse_job') then
    create role weave_pulse_job nologin nosuperuser nobypassrls nocreatedb nocreaterole noreplication;
  elsif exists(select from pg_catalog.pg_roles where rolname = 'weave_pulse_job'
    and (rolcanlogin or rolsuper or rolbypassrls or rolcreatedb or rolcreaterole or rolreplication)) then
    raise exception 'unsafe weave_pulse_job role';
  end if;
end $$;

create table private.weave_pulse_subscriptions (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references weave_workspace.project_links(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  member_did text not null check (weave_workspace.valid_did(member_did)),
  email text not null check (length(email) between 6 and 254 and email = lower(email)
    and email ~ '^[a-z0-9.!#$%&''*+/=?^_`{|}~-]{1,64}@[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)+$'),
  frequency text not null default 'weekly' check (frequency in ('weekly', 'fortnightly', 'monthly')),
  confirm_token_hash bytea unique check (octet_length(confirm_token_hash) = 32),
  confirm_expires_at timestamptz,
  confirmed_at timestamptz,
  unsubscribe_token_hash bytea not null unique check (octet_length(unsubscribe_token_hash) = 32),
  last_composed_at timestamptz,
  -- When a signed-in command last confirmed the subscriber's authority, for a group project against Certified.
  authority_checked_at timestamptz not null default clock_timestamp(),
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),
  unique (workspace_id, user_id),
  check ((confirmed_at is null and confirm_token_hash is not null and confirm_expires_at is not null)
    or (confirmed_at is not null and confirm_token_hash is null and confirm_expires_at is null))
);
create index on private.weave_pulse_subscriptions(user_id);

-- Confirmation emails asked for in the last day, so no one can use Weave to flood an address: five an hour for one
-- person, three a day to one address, a hundred an hour in all. The address is kept here only as a keyed digest
-- the Weave server computes, so this table holds no address.
create table private.weave_pulse_confirm_sends (
  user_id uuid not null references auth.users(id) on delete cascade,
  address_digest bytea not null check (octet_length(address_digest) = 32),
  sent_at timestamptz not null default clock_timestamp()
);
create index on private.weave_pulse_confirm_sends(user_id, sent_at);
create index on private.weave_pulse_confirm_sends(address_digest, sent_at);
create index on private.weave_pulse_confirm_sends(sent_at);

-- One row per subscription and week. The payload holds public data only; the address is read from the
-- subscription when the row is sent, so deleting a subscription leaves no address behind.
create table private.weave_pulse_outbox (
  id uuid primary key default gen_random_uuid(),
  subscription_id uuid not null references private.weave_pulse_subscriptions(id) on delete cascade,
  week date not null check (extract(isodow from week) = 1),
  payload jsonb not null check (jsonb_typeof(payload) = 'object' and octet_length(payload::text) <= 48000),
  accurate_token_hash bytea not null unique check (octet_length(accurate_token_hash) = 32),
  accurate_confirmed_at timestamptz,
  status text not null default 'queued' check (status in ('queued', 'sending', 'sent', 'failed', 'dropped')),
  attempts integer not null default 0 check (attempts between 0 and 3),
  lease_until timestamptz,
  provider_message_id text check (length(provider_message_id) between 1 and 200),
  -- send_unknown: the provider may have delivered it (a timeout, or a lease that ran out mid-send), so it is
  -- never sent again.
  failure_code text check (failure_code in ('provider_rejected', 'provider_unavailable', 'invalid_recipient',
    'subscription_lapsed', 'render_failed', 'send_unknown')),
  created_at timestamptz not null default clock_timestamp(),
  sent_at timestamptz,
  unique (subscription_id, week)
);
create index on private.weave_pulse_outbox(status, created_at);

-- No policies: only the functions below, which run as the owner, read or write these rows.
alter table private.weave_pulse_subscriptions enable row level security;
alter table private.weave_pulse_confirm_sends enable row level security;
alter table private.weave_pulse_outbox enable row level security;
revoke all on private.weave_pulse_subscriptions, private.weave_pulse_confirm_sends, private.weave_pulse_outbox
  from public, anon, authenticated, service_role;

-- When a project last confirmed a listing through "still accurate". A new publication starts unconfirmed.
alter table weave_workspace.support_listings add column confirmed_at timestamptz;
create function weave_workspace.support_listing_confirmation_reset() returns trigger
language plpgsql set search_path = '' as $$
begin
  if new.cid is distinct from old.cid or new.status <> 'published' then new.confirmed_at := null; end if;
  return new;
end $$;
create trigger support_listing_confirmation_reset before update on weave_workspace.support_listings
  for each row execute function weave_workspace.support_listing_confirmation_reset();

-- Publish authority as Platform holds it, for the run and the email links, which have no session: the
-- repository's own DID for a personal project, or an unsuspended editor or admin grant for a group project that a
-- signed-in command confirmed against Certified within 90 days. Signed-in commands check the live group role
-- through link_result instead, and refresh the date.
create function private.weave_pulse_can_publish(p_workspace uuid, p_user uuid, p_did text, p_checked timestamptz)
returns boolean language sql stable set search_path = '' as $$
  select exists(select from weave_workspace.project_links l where l.id = p_workspace and (
    (l.group_did is null and l.repository_did = p_did)
    or (l.group_did is not null and p_checked > clock_timestamp() - interval '90 days'
      and exists(select from weave_workspace.access_grants g
        where g.workspace_id = l.id and g.user_id = p_user and g.member_did = p_did and g.suspended_at is null
          and g.access_role in ('editor', 'admin')))))
$$;

-- The project's listings that are public now, as a pulse names them: public fields only.
create function private.weave_pulse_listings(p_workspace uuid) returns jsonb
language sql stable set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('kind', c.kind, 'entryId', c.entry_id, 'cid', c.cid,
      'title', c.record->>'title') order by c.kind, c.entry_id), '[]'::jsonb)
  from weave_workspace.project_links l
  cross join lateral private.weave_current_support_listings(l.project_uri) c
  where l.id = p_workspace and c.workspace_id = l.id
$$;

-- The Monday of the current week in UTC. A pulse is due once per week, fortnight or four weeks.
create function private.weave_pulse_week() returns date
language sql stable set search_path = '' as $$
  select date_trunc('week', clock_timestamp() at time zone 'UTC')::date
$$;
create function private.weave_pulse_is_due(p_frequency text, p_last timestamptz) returns boolean
language sql stable set search_path = '' as $$
  select p_last is null or (p_last at time zone 'UTC')::date < private.weave_pulse_week() - case p_frequency
    when 'weekly' then 0 when 'fortnightly' then 7 else 21 end
$$;

create function private.weave_pulse_hash(p_hex text) returns bytea
language sql immutable set search_path = '' as $$
  select case when p_hex ~ '^[0-9a-f]{64}$' then decode(p_hex, 'hex') end
$$;

create function private.weave_pulse_state(p_sub private.weave_pulse_subscriptions, p_workspace uuid) returns jsonb
language sql stable set search_path = '' as $$
  select jsonb_build_object(
    'status', case when p_sub.id is null then 'none' when p_sub.confirmed_at is null then 'pending' else 'subscribed' end,
    'email', p_sub.email, 'frequency', p_sub.frequency, 'expiresAt', p_sub.confirm_expires_at,
    'hasListings', jsonb_array_length(private.weave_pulse_listings(p_workspace)) > 0)
$$;

-- Signed-in commands, through the workspace runtime only. The Weave server checks the session and the live
-- group role first, as it does for support_command.
create function weave_workspace.pulse_command(
  p_actor uuid, p_session uuid, p_did text, p_id uuid, p_group_role text, p_action text, p_data jsonb
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  link weave_workspace.project_links; access jsonb; sub private.weave_pulse_subscriptions;
  address text; cadence text; confirm_hash bytea; unsubscribe_hash bytea; address_hash bytea;
begin
  if p_did is null or weave_workspace.weave_project_actor(p_actor, p_session) is distinct from p_did then
    raise sqlstate 'PT401' using message = 'sign_in_required';
  end if;
  if jsonb_typeof(p_data) is distinct from 'object' or octet_length(p_data::text) > 2000 then
    raise sqlstate 'PT400' using message = 'invalid_data';
  end if;
  select * into link from weave_workspace.project_links where id = p_id;
  if not found then raise sqlstate 'PT404' using message = 'not_found'; end if;
  -- Same lock as setup, grants and suspension, then authority read again after it. A second lock per person
  -- makes the confirmation caps exact when one person subscribes to two projects at once.
  perform pg_advisory_xact_lock(hashtextextended('weave-project:' || link.project_uri, 0));
  perform pg_advisory_xact_lock(hashtextextended('weave-pulse:' || p_actor::text, 0));
  if weave_workspace.weave_project_actor(p_actor, p_session) is distinct from p_did then
    raise sqlstate 'PT401' using message = 'sign_in_required';
  end if;
  select * into link from weave_workspace.project_links where id = p_id;
  if not found then raise sqlstate 'PT404' using message = 'not_found'; end if;
  select * into sub from private.weave_pulse_subscriptions where workspace_id = p_id and user_id = p_actor for update;
  -- Anyone may end their own subscription, whatever their authority now.
  if p_action = 'pulse_unsubscribe' then
    delete from private.weave_pulse_subscriptions where workspace_id = p_id and user_id = p_actor;
    return jsonb_build_object('status', 'none', 'hasListings', jsonb_array_length(private.weave_pulse_listings(p_id)) > 0);
  end if;
  access := weave_workspace.link_result(link, p_actor, p_did, p_group_role);
  if access->>'status' <> 'linked' or (link.group_did is null and link.repository_did <> p_did) then
    raise sqlstate 'PT404' using message = 'not_found';
  end if;
  if access->>'accessRole' not in ('editor', 'admin') then
    raise sqlstate 'PT403' using message = 'workspace_edit_required';
  end if;
  -- The Weave server checked this person's Certified role just now, and Platform their grant.
  if sub.id is not null then
    update private.weave_pulse_subscriptions set authority_checked_at = clock_timestamp(), member_did = p_did
      where id = sub.id returning * into sub;
  end if;
  if p_action = 'pulse_state' then
    return private.weave_pulse_state(sub, p_id);
  end if;
  cadence := coalesce(p_data->>'frequency', 'weekly');
  if cadence not in ('weekly', 'fortnightly', 'monthly') then raise sqlstate 'PT400' using message = 'invalid_data'; end if;
  if p_action = 'pulse_frequency' then
    if sub.id is null then raise sqlstate 'PT404' using message = 'not_found'; end if;
    update private.weave_pulse_subscriptions set frequency = cadence, updated_at = clock_timestamp()
      where id = sub.id returning * into sub;
    return private.weave_pulse_state(sub, p_id);
  end if;
  if p_action <> 'pulse_subscribe' then raise sqlstate 'PT400' using message = 'invalid_data'; end if;

  address := lower(btrim(p_data->>'email'));
  confirm_hash := private.weave_pulse_hash(p_data->>'confirmTokenHash');
  unsubscribe_hash := private.weave_pulse_hash(p_data->>'unsubscribeTokenHash');
  address_hash := private.weave_pulse_hash(p_data->>'addressDigest');
  if address is null or length(address) not between 6 and 254 or confirm_hash is null or unsubscribe_hash is null
    or address_hash is null
    or address !~ '^[a-z0-9.!#$%&''*+/=?^_`{|}~-]{1,64}@[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)+$' then
    raise sqlstate 'PT400' using message = 'invalid_data';
  end if;
  if jsonb_array_length(private.weave_pulse_listings(p_id)) = 0 then
    raise sqlstate 'PT409' using message = 'listing_required';
  end if;
  -- The same confirmed address only changes the frequency, and sends nothing.
  if sub.id is not null and sub.confirmed_at is not null and sub.email = address then
    update private.weave_pulse_subscriptions set frequency = cadence, updated_at = clock_timestamp()
      where id = sub.id returning * into sub;
    return private.weave_pulse_state(sub, p_id) || jsonb_build_object('sendConfirmation', false);
  end if;
  if (sub.id is not null and sub.updated_at > clock_timestamp() - interval '1 minute')
    or (select count(*) from private.weave_pulse_confirm_sends c
        where c.user_id = p_actor and c.sent_at > clock_timestamp() - interval '1 hour') >= 5
    or (select count(*) from private.weave_pulse_confirm_sends c
        where c.address_digest = address_hash and c.sent_at > clock_timestamp() - interval '1 day') >= 3
    or (select count(*) from private.weave_pulse_confirm_sends c where c.sent_at > clock_timestamp() - interval '1 hour') >= 100 then
    raise sqlstate 'PT429' using message = 'rate_limited';
  end if;
  insert into private.weave_pulse_subscriptions as s(workspace_id, user_id, member_did, email, frequency,
      confirm_token_hash, confirm_expires_at, confirmed_at, unsubscribe_token_hash)
    values (p_id, p_actor, p_did, address, cadence, confirm_hash, clock_timestamp() + interval '24 hours', null,
      unsubscribe_hash)
    on conflict (workspace_id, user_id) do update set member_did = excluded.member_did, email = excluded.email,
      frequency = excluded.frequency, confirm_token_hash = excluded.confirm_token_hash,
      confirm_expires_at = excluded.confirm_expires_at, confirmed_at = null,
      unsubscribe_token_hash = excluded.unsubscribe_token_hash, authority_checked_at = clock_timestamp(),
      updated_at = clock_timestamp()
    returning * into sub;
  insert into private.weave_pulse_confirm_sends(user_id, address_digest) values (p_actor, address_hash);
  return private.weave_pulse_state(sub, p_id) || jsonb_build_object('sendConfirmation', true);
exception
  when unique_violation then raise sqlstate 'PT409' using message = 'pulse_conflict';
end $$;

-- The links in the emails, with no session: each finds its row by the digest of its token. An answer never
-- says whether another person's address is subscribed.
create function weave_workspace.pulse_confirm(p_token_hash bytea) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare sub private.weave_pulse_subscriptions; uri text;
begin
  if p_token_hash is null or octet_length(p_token_hash) <> 32 then raise sqlstate 'PT400' using message = 'invalid_data'; end if;
  select * into sub from private.weave_pulse_subscriptions where confirm_token_hash = p_token_hash for update;
  if not found then return jsonb_build_object('status', 'not_found'); end if;
  -- An expired or lapsed confirmation takes its address with it.
  if sub.confirm_expires_at <= clock_timestamp() then
    delete from private.weave_pulse_subscriptions where id = sub.id;
    return jsonb_build_object('status', 'expired');
  end if;
  if not private.weave_pulse_can_publish(sub.workspace_id, sub.user_id, sub.member_did, sub.authority_checked_at) then
    delete from private.weave_pulse_subscriptions where id = sub.id;
    return jsonb_build_object('status', 'lapsed');
  end if;
  update private.weave_pulse_subscriptions set confirmed_at = clock_timestamp(), confirm_token_hash = null,
    confirm_expires_at = null, updated_at = clock_timestamp() where id = sub.id;
  select project_uri into uri from weave_workspace.project_links where id = sub.workspace_id;
  return jsonb_build_object('status', 'confirmed', 'projectUri', uri, 'frequency', sub.frequency);
end $$;

create function weave_workspace.pulse_unsubscribe(p_token_hash bytea) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare deleted integer;
begin
  if p_token_hash is null or octet_length(p_token_hash) <> 32 then raise sqlstate 'PT400' using message = 'invalid_data'; end if;
  delete from private.weave_pulse_subscriptions where unsubscribe_token_hash = p_token_hash;
  get diagnostics deleted = row_count;
  -- The token is 256 bits, so saying it found nothing tells a stranger nothing; it tells the subscriber the truth.
  return jsonb_build_object('status', case when deleted = 1 then 'unsubscribed' else 'not_found' end);
end $$;

create function weave_workspace.pulse_accurate(p_token_hash bytea) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare pulse private.weave_pulse_outbox; sub private.weave_pulse_subscriptions; total integer; confirmed integer;
begin
  if p_token_hash is null or octet_length(p_token_hash) <> 32 then raise sqlstate 'PT400' using message = 'invalid_data'; end if;
  select * into pulse from private.weave_pulse_outbox where accurate_token_hash = p_token_hash and status = 'sent' for update;
  if not found or pulse.created_at < clock_timestamp() - interval '30 days' then
    return jsonb_build_object('status', 'not_found');
  end if;
  select * into sub from private.weave_pulse_subscriptions where id = pulse.subscription_id;
  if not private.weave_pulse_can_publish(sub.workspace_id, sub.user_id, sub.member_did, sub.authority_checked_at) then
    return jsonb_build_object('status', 'lapsed');
  end if;
  total := jsonb_array_length(pulse.payload->'listings');
  if pulse.accurate_confirmed_at is not null then
    return jsonb_build_object('status', 'already_confirmed', 'confirmedAt', pulse.accurate_confirmed_at);
  end if;
  -- Only listings still public exactly as the pulse showed them. Nothing here publishes or withdraws.
  update weave_workspace.support_listings l set confirmed_at = clock_timestamp()
    from jsonb_to_recordset(pulse.payload->'listings') as x(kind text, "entryId" uuid, cid text)
    where l.workspace_id = sub.workspace_id and l.kind = x.kind and l.entry_id = x."entryId" and l.cid = x.cid
      and l.status = 'published';
  get diagnostics confirmed = row_count;
  update private.weave_pulse_outbox set accurate_confirmed_at = clock_timestamp() where id = pulse.id;
  return jsonb_build_object('status', 'confirmed', 'confirmed', confirmed, 'changed', total - confirmed);
end $$;

-- The daily run, through weave_pulse_job only.
create function private.weave_pulse_due(p_limit integer) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('subscriptionId', d.id, 'workspaceId', d.workspace_id,
      'projectUri', d.project_uri, 'frequency', d.frequency, 'week', private.weave_pulse_week(),
      'previousPartners', d.previous) order by d.last_composed_at nulls first, d.id), '[]'::jsonb)
  from (
    select s.id, s.workspace_id, l.project_uri, s.frequency, s.last_composed_at,
      coalesce((select o.payload->'partnerKeys' from private.weave_pulse_outbox o where o.subscription_id = s.id
        order by o.week desc limit 1), '[]'::jsonb) previous
    from private.weave_pulse_subscriptions s join weave_workspace.project_links l on l.id = s.workspace_id
    where s.confirmed_at is not null and private.weave_pulse_is_due(s.frequency, s.last_composed_at)
      and private.weave_pulse_can_publish(s.workspace_id, s.user_id, s.member_did, s.authority_checked_at)
      and not exists(select from private.weave_pulse_outbox o where o.subscription_id = s.id
        and o.week = private.weave_pulse_week())
      and exists(select from private.weave_current_support_listings(l.project_uri) c where c.workspace_id = l.id)
    order by s.last_composed_at nulls first, s.id
    limit least(greatest(coalesce(p_limit, 50), 1), 200)
  ) d
$$;

-- The public inputs for one subscription's pulse: the listing search for its project, as listing_search reads it.
create function private.weave_pulse_inputs(p_subscription uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('subscriptionId', s.id, 'workspaceId', s.workspace_id, 'projectUri', l.project_uri,
    'listings', private.weave_pulse_listings(s.workspace_id), 'shortlist', private.weave_listing_shortlist(s.workspace_id))
  from private.weave_pulse_subscriptions s join weave_workspace.project_links l on l.id = s.workspace_id
  where s.id = p_subscription and s.confirmed_at is not null
$$;

-- Queues one pulse, or with no payload records an empty week, so the run does not compose it again.
create function private.weave_pulse_enqueue(p_subscription uuid, p_payload jsonb, p_accurate_token_hash bytea)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare sub private.weave_pulse_subscriptions; listings jsonb; queued uuid;
begin
  select * into sub from private.weave_pulse_subscriptions where id = p_subscription for update;
  if not found or sub.confirmed_at is null or not private.weave_pulse_is_due(sub.frequency, sub.last_composed_at)
    or not private.weave_pulse_can_publish(sub.workspace_id, sub.user_id, sub.member_did, sub.authority_checked_at) then
    return jsonb_build_object('status', 'not_due');
  end if;
  if p_payload is null then
    update private.weave_pulse_subscriptions set last_composed_at = clock_timestamp() where id = sub.id;
    return jsonb_build_object('status', 'empty');
  end if;
  listings := private.weave_pulse_listings(sub.workspace_id);
  if jsonb_typeof(p_payload) is distinct from 'object' or (p_payload - array['partners', 'funds', 'partnerKeys']) <> '{}'::jsonb
    or jsonb_typeof(p_payload->'partners') is distinct from 'array' or jsonb_array_length(p_payload->'partners') > 5
    or jsonb_typeof(p_payload->'funds') is distinct from 'array' or jsonb_array_length(p_payload->'funds') > 5
    or jsonb_typeof(p_payload->'partnerKeys') is distinct from 'array' or jsonb_array_length(p_payload->'partnerKeys') > 50
    or exists(select from jsonb_array_elements(p_payload->'partnerKeys') k where jsonb_typeof(k) <> 'string' or length(k #>> '{}') > 400)
    or p_accurate_token_hash is null or octet_length(p_accurate_token_hash) <> 32 then
    raise sqlstate 'PT400' using message = 'invalid_data';
  end if;
  if jsonb_array_length(listings) = 0 then return jsonb_build_object('status', 'not_due'); end if;
  -- Platform names the listings "still accurate" may confirm; the payload cannot.
  insert into private.weave_pulse_outbox(subscription_id, week, payload, accurate_token_hash)
    values (sub.id, private.weave_pulse_week(), p_payload || jsonb_build_object('listings', listings), p_accurate_token_hash)
    on conflict (subscription_id, week) do nothing returning private.weave_pulse_outbox.id into queued;
  update private.weave_pulse_subscriptions set last_composed_at = clock_timestamp() where id = sub.id;
  return jsonb_build_object('status', case when queued is null then 'exists' else 'queued' end, 'outboxId', queued);
end $$;

-- Claims pulses to send with a lease. Each claim re-checks the subscription; a lapsed one is dropped unsent.
create function private.weave_pulse_claim(p_limit integer) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare item record; claimed jsonb := '[]'::jsonb;
begin
  -- A lease that ran out mid-send may have been delivered, so it is never sent again.
  update private.weave_pulse_outbox set status = 'failed', failure_code = 'send_unknown', attempts = 3, lease_until = null
    where status = 'sending' and lease_until < clock_timestamp();
  for item in
    select o.id, o.week, o.payload, s.id subscription, s.workspace_id, s.email, s.user_id, s.member_did, s.confirmed_at,
      s.authority_checked_at, s.unsubscribe_token_hash
    from private.weave_pulse_outbox o join private.weave_pulse_subscriptions s on s.id = o.subscription_id
    where o.created_at > clock_timestamp() - interval '3 days'
      and (o.status = 'queued' or (o.status = 'failed' and o.attempts < 3))
    order by o.created_at, o.id
    limit least(greatest(coalesce(p_limit, 50), 1), 100)
    for update of o skip locked
  loop
    if item.confirmed_at is null
      or not private.weave_pulse_can_publish(item.workspace_id, item.user_id, item.member_did, item.authority_checked_at) then
      update private.weave_pulse_outbox set status = 'dropped', failure_code = 'subscription_lapsed', lease_until = null
        where id = item.id;
      continue;
    end if;
    update private.weave_pulse_outbox set status = 'sending', attempts = attempts + 1,
      lease_until = clock_timestamp() + interval '10 minutes' where id = item.id;
    claimed := claimed || jsonb_build_array(jsonb_build_object('outboxId', item.id, 'subscriptionId', item.subscription,
      'workspaceId', item.workspace_id, 'userId', item.user_id, 'week', item.week, 'email', item.email,
      'unsubscribeTokenHash', encode(item.unsubscribe_token_hash, 'hex'), 'payload', item.payload));
  end loop;
  return claimed;
end $$;

-- After a change of WEAVE_PULSE_TOKEN_KEY, the run stores the digest of the unsubscribe token it now sends, so the
-- link in every email still works.
create function private.weave_pulse_rekey(p_subscription uuid, p_unsubscribe_token_hash bytea)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare updated integer;
begin
  if p_unsubscribe_token_hash is null or octet_length(p_unsubscribe_token_hash) <> 32 then
    raise sqlstate 'PT400' using message = 'invalid_data';
  end if;
  update private.weave_pulse_subscriptions set unsubscribe_token_hash = p_unsubscribe_token_hash where id = p_subscription;
  get diagnostics updated = row_count;
  return jsonb_build_object('status', case when updated = 1 then 'rekeyed' else 'not_found' end);
end $$;

create function private.weave_pulse_result(p_outbox uuid, p_provider_message_id text, p_failure_code text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare updated integer;
begin
  if (p_provider_message_id is null) = (p_failure_code is null) then raise sqlstate 'PT400' using message = 'invalid_data'; end if;
  update private.weave_pulse_outbox set lease_until = null,
      status = case when p_failure_code is null then 'sent' else 'failed' end,
      provider_message_id = p_provider_message_id, failure_code = p_failure_code,
      sent_at = case when p_failure_code is null then clock_timestamp() end,
      -- A recipient or request the provider refuses is not retried.
      attempts = case when p_failure_code in ('invalid_recipient', 'provider_rejected', 'render_failed', 'send_unknown') then 3
        else attempts end
    where id = p_outbox and status = 'sending';
  get diagnostics updated = row_count;
  return jsonb_build_object('status', case when updated = 1 then 'recorded' else 'not_sending' end);
end $$;

-- Deletes what the pulse no longer needs: sent pulses after 30 days, expired confirmations, subscriptions whose
-- subscriber can no longer publish, and the confirmation counter after a day.
create function private.weave_pulse_prune() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare pulses integer; pending integer; lapsed integer;
begin
  delete from private.weave_pulse_outbox where created_at < clock_timestamp() - interval '30 days';
  get diagnostics pulses = row_count;
  delete from private.weave_pulse_subscriptions where confirmed_at is null and confirm_expires_at <= clock_timestamp();
  get diagnostics pending = row_count;
  delete from private.weave_pulse_subscriptions s
    where not private.weave_pulse_can_publish(s.workspace_id, s.user_id, s.member_did, s.authority_checked_at);
  get diagnostics lapsed = row_count;
  delete from private.weave_pulse_confirm_sends where sent_at < clock_timestamp() - interval '1 day';
  return jsonb_build_object('pulses', pulses, 'pending', pending, 'lapsed', lapsed);
end $$;

revoke all on function private.weave_pulse_can_publish(uuid,uuid,text,timestamptz), private.weave_pulse_listings(uuid),
  private.weave_pulse_week(), private.weave_pulse_is_due(text,timestamptz), private.weave_pulse_hash(text),
  private.weave_pulse_state(private.weave_pulse_subscriptions,uuid),
  weave_workspace.support_listing_confirmation_reset(),
  weave_workspace.pulse_command(uuid,uuid,text,uuid,text,text,jsonb), weave_workspace.pulse_confirm(bytea),
  weave_workspace.pulse_unsubscribe(bytea), weave_workspace.pulse_accurate(bytea),
  private.weave_pulse_due(integer), private.weave_pulse_inputs(uuid), private.weave_pulse_enqueue(uuid,jsonb,bytea),
  private.weave_pulse_claim(integer), private.weave_pulse_rekey(uuid,bytea), private.weave_pulse_result(uuid,text,text),
  private.weave_pulse_prune()
  from public, anon, authenticated, service_role;
grant execute on function weave_workspace.pulse_command(uuid,uuid,text,uuid,text,text,jsonb),
  weave_workspace.pulse_confirm(bytea), weave_workspace.pulse_unsubscribe(bytea), weave_workspace.pulse_accurate(bytea)
  to weave_workspace_runtime;
grant usage on schema private to weave_pulse_job;
grant execute on function private.weave_pulse_due(integer), private.weave_pulse_inputs(uuid),
  private.weave_pulse_enqueue(uuid,jsonb,bytea), private.weave_pulse_claim(integer), private.weave_pulse_rekey(uuid,bytea),
  private.weave_pulse_result(uuid,text,text), private.weave_pulse_prune()
  to weave_pulse_job;
