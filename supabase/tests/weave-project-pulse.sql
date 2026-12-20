-- Disposable database only; synthetic identities, projects, listings and addresses, and all fixture rows roll back.
-- D50: a weekly update (pulse) belongs to a linked project with listings currently published. Only someone who can
-- publish for the project subscribes, with an address they confirm; the daily run composes, sends and prunes; and
-- "still accurate" confirms listings without ever publishing or withdrawing one.
begin;
create function pg_temp.assert_pulse(ok boolean, message text) returns void
language plpgsql as $$ begin if ok is distinct from true then raise exception '%', message; end if; end $$;
-- The refusal a statement meets, as `sqlstate message`, or `accepted`. A refused statement changes nothing.
create function pg_temp.refusal(p_statement text) returns text
language plpgsql as $$
begin
  execute p_statement;
  return 'accepted';
exception when others then
  return sqlstate || ' ' || sqlerrm;
end $$;
create function pg_temp.digest(p_token text) returns bytea language sql immutable as $$
  select sha256(convert_to(p_token, 'UTF8')) $$;
create function pg_temp.hex(p_token text) returns text language sql immutable as $$
  select encode(sha256(convert_to(p_token, 'UTF8')), 'hex') $$;

-- 1. Who may run what. The workspace runtime subscribes and follows the email links; weave_pulse_job runs the
-- daily work; nobody else reaches either, and nobody reads the tables directly.
select pg_temp.assert_pulse(not r.rolcanlogin and not r.rolsuper and not r.rolbypassrls and not r.rolcreaterole,
  'weave_pulse_job must be a restricted role') from pg_roles r where r.rolname = 'weave_pulse_job';
select pg_temp.assert_pulse(has_function_privilege('weave_workspace_runtime', f, 'execute'), 'the workspace runtime must run ' || f)
  from unnest(array['weave_workspace.pulse_command(uuid,uuid,text,uuid,text,text,jsonb)', 'weave_workspace.pulse_confirm(bytea)',
    'weave_workspace.pulse_unsubscribe(bytea)', 'weave_workspace.pulse_accurate(bytea)']) f;
select pg_temp.assert_pulse(has_function_privilege('weave_pulse_job', f, 'execute'), 'weave_pulse_job must run ' || f)
  from unnest(array['private.weave_pulse_due(integer)', 'private.weave_pulse_inputs(uuid)',
    'private.weave_pulse_enqueue(uuid,jsonb,bytea)', 'private.weave_pulse_claim(integer)', 'private.weave_pulse_rekey(uuid,bytea)',
    'private.weave_pulse_result(uuid,text,text)', 'private.weave_pulse_prune()']) f;
select pg_temp.assert_pulse(not has_function_privilege(r, f, 'execute'), r || ' must not run ' || f)
  from unnest(array['public', 'anon', 'authenticated', 'service_role', 'weave_pulse_job']) r,
    unnest(array['weave_workspace.pulse_command(uuid,uuid,text,uuid,text,text,jsonb)', 'weave_workspace.pulse_confirm(bytea)',
      'weave_workspace.pulse_unsubscribe(bytea)', 'weave_workspace.pulse_accurate(bytea)']) f;
select pg_temp.assert_pulse(not has_function_privilege(r, f, 'execute'), r || ' must not run ' || f)
  from unnest(array['public', 'anon', 'authenticated', 'service_role', 'weave_workspace_runtime']) r,
    unnest(array['private.weave_pulse_due(integer)', 'private.weave_pulse_inputs(uuid)',
      'private.weave_pulse_enqueue(uuid,jsonb,bytea)', 'private.weave_pulse_claim(integer)',
      'private.weave_pulse_result(uuid,text,text)', 'private.weave_pulse_prune()', 'private.weave_pulse_rekey(uuid,bytea)',
      'private.weave_pulse_can_publish(uuid,uuid,text,timestamptz)', 'private.weave_pulse_listings(uuid)']) f;
select pg_temp.assert_pulse(not has_table_privilege(r, t, p), r || ' must not ' || p || ' ' || t)
  from unnest(array['anon', 'authenticated', 'service_role', 'weave_workspace_runtime', 'weave_pulse_job']) r,
    unnest(array['private.weave_pulse_subscriptions', 'private.weave_pulse_outbox', 'private.weave_pulse_confirm_sends']) t,
    unnest(array['select', 'insert', 'update', 'delete']) p;
select pg_temp.assert_pulse(c.relrowsecurity, c.oid::regclass || ' must have row-level security')
  from pg_class c where c.oid in ('private.weave_pulse_subscriptions'::regclass, 'private.weave_pulse_outbox'::regclass,
    'private.weave_pulse_confirm_sends'::regclass);
select pg_temp.assert_pulse(not r.rolsuper, p.oid::regprocedure || ' must be created under a non-superuser')
  from pg_proc p join pg_roles r on r.oid = p.proowner join pg_namespace n on n.oid = p.pronamespace
  where p.proname like 'pulse\_%' and n.nspname = 'weave_workspace' or p.proname like 'weave\_pulse\_%';

-- Pat owns a personal project. Dana is an admin of a group's workspace, Ed an editor and Vi a viewer; Bo has no grant.
insert into auth.users(id, email_confirmed_at) values
  ('f1100000-0000-4000-8000-000000000001', now()), ('f1100000-0000-4000-8000-000000000002', now()),
  ('f1100000-0000-4000-8000-000000000003', now()), ('f1100000-0000-4000-8000-000000000004', now()),
  ('f1100000-0000-4000-8000-000000000005', now());
insert into auth.sessions(id, user_id) values
  ('f1200000-0000-4000-8000-000000000001', 'f1100000-0000-4000-8000-000000000001'),
  ('f1200000-0000-4000-8000-000000000002', 'f1100000-0000-4000-8000-000000000002'),
  ('f1200000-0000-4000-8000-000000000003', 'f1100000-0000-4000-8000-000000000003'),
  ('f1200000-0000-4000-8000-000000000004', 'f1100000-0000-4000-8000-000000000004'),
  ('f1200000-0000-4000-8000-000000000005', 'f1100000-0000-4000-8000-000000000005');
insert into auth.identities(user_id, provider, provider_id) values
  ('f1100000-0000-4000-8000-000000000001', 'custom:certified', 'https://certified.one|did:plc:patpppppppppppppppppppp'),
  ('f1100000-0000-4000-8000-000000000002', 'custom:certified', 'https://certified.one|did:plc:danadddddddddddddddddddd'),
  ('f1100000-0000-4000-8000-000000000003', 'custom:certified', 'https://certified.one|did:plc:edeeeeeeeeeeeeeeeeeeeeee'),
  ('f1100000-0000-4000-8000-000000000004', 'custom:certified', 'https://certified.one|did:plc:viivvvvvvvvvvvvvvvvvvvvv'),
  ('f1100000-0000-4000-8000-000000000005', 'custom:certified', 'https://certified.one|did:plc:boobbbbbbbbbbbbbbbbbbbbb');
create temp table people(n integer primary key, user_id uuid, session_id uuid, did text);
insert into people values
  (1, 'f1100000-0000-4000-8000-000000000001', 'f1200000-0000-4000-8000-000000000001', 'did:plc:patpppppppppppppppppppp'),
  (2, 'f1100000-0000-4000-8000-000000000002', 'f1200000-0000-4000-8000-000000000002', 'did:plc:danadddddddddddddddddddd'),
  (3, 'f1100000-0000-4000-8000-000000000003', 'f1200000-0000-4000-8000-000000000003', 'did:plc:edeeeeeeeeeeeeeeeeeeeeee'),
  (4, 'f1100000-0000-4000-8000-000000000004', 'f1200000-0000-4000-8000-000000000004', 'did:plc:viivvvvvvvvvvvvvvvvvvvvv'),
  (5, 'f1100000-0000-4000-8000-000000000005', 'f1200000-0000-4000-8000-000000000005', 'did:plc:boobbbbbbbbbbbbbbbbbbbbb');
grant select on people to weave_workspace_runtime;
insert into weave_workspace.project_links(id, project_uri, repository_did, group_did, cid, linked_by) values
  ('f1300000-0000-4000-8000-000000000001', 'at://did:plc:patpppppppppppppppppppp/org.hypercerts.collection/3mpulsepersonal',
   'did:plc:patpppppppppppppppppppp', null, 'bafyfixture', 'f1100000-0000-4000-8000-000000000001'),
  ('f1300000-0000-4000-8000-000000000002', 'at://did:plc:pulsegroupgggggggggggggg/org.hypercerts.collection/3mpulsegroupaa',
   'did:plc:pulsegroupgggggggggggggg', 'did:plc:pulsegroupgggggggggggggg', 'bafyfixture', 'f1100000-0000-4000-8000-000000000002'),
  ('f1300000-0000-4000-8000-000000000003', 'at://did:plc:boobbbbbbbbbbbbbbbbbbbbb/org.hypercerts.collection/3mpulsequietaa',
   'did:plc:boobbbbbbbbbbbbbbbbbbbbb', null, 'bafyfixture', 'f1100000-0000-4000-8000-000000000005');
insert into weave_workspace.access_grants(workspace_id, user_id, member_did, access_role) values
  ('f1300000-0000-4000-8000-000000000002', 'f1100000-0000-4000-8000-000000000002', 'did:plc:danadddddddddddddddddddd', 'admin'),
  ('f1300000-0000-4000-8000-000000000002', 'f1100000-0000-4000-8000-000000000003', 'did:plc:edeeeeeeeeeeeeeeeeeeeeee', 'editor'),
  ('f1300000-0000-4000-8000-000000000002', 'f1100000-0000-4000-8000-000000000004', 'did:plc:viivvvvvvvvvvvvvvvvvvvvv', 'viewer');
-- Pat's project has two listings public and one withdrawn; the group's has one; Bo's quiet project has none.
insert into weave_workspace.support_listings(workspace_id, kind, entry_id, rkey, operation_id, actor_id, entry_revision,
    record_value, status, cid, source)
select l.id, v.kind, v.entry, v.rkey, gen_random_uuid(), l.linked_by, 1,
  jsonb_build_object('$type', 'com.regencommons.weave.supportListing', 'projectUri', l.project_uri, 'kind', v.kind,
    'status', 'open', 'title', v.title, 'capitalForms', jsonb_build_array('social'), 'createdAt', '2026-11-20T00:00:00Z'),
  v.status, 'b' || repeat(v.letter, 58), 'draft'
from (values
  ('f1300000-0000-4000-8000-000000000001'::uuid, 'need', 'f1400000-0000-4000-8000-000000000001'::uuid, '3mpulseaaaaaa', 'Seed swap', 'published', 'a'),
  ('f1300000-0000-4000-8000-000000000001', 'offer', 'f1400000-0000-4000-8000-000000000002', '3mpulsebbbbbb', 'Tool library', 'published', 'b'),
  ('f1300000-0000-4000-8000-000000000001', 'need', 'f1400000-0000-4000-8000-000000000003', '3mpulsecccccc', 'Old ask', 'withdrawn', 'c'),
  ('f1300000-0000-4000-8000-000000000002', 'need', 'f1400000-0000-4000-8000-000000000004', '3mpulsedddddd', 'Drying racks', 'published', 'd')
) v(workspace, kind, entry, rkey, title, status, letter)
join weave_workspace.project_links l on l.id = v.workspace;

-- A signed-in command as the Weave server sends it, through the workspace runtime.
create function pg_temp.pulse(p_person integer, p_workspace uuid, p_role text, p_action text, p_data jsonb) returns jsonb
language sql as $$
  select weave_workspace.pulse_command(p.user_id, p.session_id, p.did, p_workspace, p_role, p_action, p_data)
  from pg_temp.people p where p.n = p_person $$;
create function pg_temp.subscribe(p_person integer, p_workspace uuid, p_role text, p_email text, p_token text) returns jsonb
language sql as $$
  select pg_temp.pulse(p_person, p_workspace, p_role, 'pulse_subscribe', jsonb_build_object('email', p_email,
    'frequency', 'weekly', 'confirmTokenHash', pg_temp.hex('confirm:' || p_token),
    'unsubscribeTokenHash', pg_temp.hex('unsubscribe:' || p_person || ':' || p_workspace),
    'addressDigest', pg_temp.hex('address:' || lower(btrim(p_email))))) $$;

set local role weave_workspace_runtime;
-- 2. Only someone who can publish for the project subscribes, with a real address, to a project that has a listing.
select pg_temp.assert_pulse(pg_temp.refusal(format('select pg_temp.subscribe(4, %L, %L, %L, %L)',
    'f1300000-0000-4000-8000-000000000002', 'member', 'vi@example.org', 'vi')) = 'PT403 workspace_edit_required',
  'a viewer must not subscribe');
select pg_temp.assert_pulse(pg_temp.refusal(format('select pg_temp.subscribe(5, %L, %L, %L, %L)',
    'f1300000-0000-4000-8000-000000000002', 'member', 'bo@example.org', 'bo')) = 'PT404 not_found',
  'someone with no grant must not subscribe');
select pg_temp.assert_pulse(pg_temp.refusal(format('select pg_temp.subscribe(5, %L, null, %L, %L)',
    'f1300000-0000-4000-8000-000000000001', 'bo@example.org', 'bo')) = 'PT404 not_found',
  'another DID must not subscribe to a personal project');
select pg_temp.assert_pulse(pg_temp.refusal(format('select pg_temp.subscribe(3, %L, null, %L, %L)',
    'f1300000-0000-4000-8000-000000000002', 'ed@example.org', 'ed')) = 'PT404 not_found',
  'a group editor whose Certified membership the server did not confirm must not subscribe');
select pg_temp.assert_pulse(pg_temp.refusal(format(
    'select weave_workspace.pulse_command(%L, %L, %L, %L, null, %L, %L)', 'f1100000-0000-4000-8000-000000000001',
    'f1200000-0000-4000-8000-000000000002', 'did:plc:patpppppppppppppppppppp', 'f1300000-0000-4000-8000-000000000001',
    'pulse_state', '{}')) = 'PT401 sign_in_required', 'another person''s session must not act for Pat');
select pg_temp.assert_pulse(pg_temp.refusal(format('select pg_temp.subscribe(1, %L, null, %L, %L)',
    'f1300000-0000-4000-8000-000000000001', e, 'pat')) = 'PT400 invalid_data', 'the address ' || e || ' must be refused')
  from unnest(array['not an address', 'pat@', '@example.org', 'pat@example', 'pat @example.org', repeat('a', 250) || '@example.org']) e;
select pg_temp.assert_pulse(pg_temp.refusal(format('select pg_temp.pulse(1, %L, null, %L, %L)',
    'f1300000-0000-4000-8000-000000000001', 'pulse_subscribe', jsonb_build_object('email', 'pat@example.org',
      'confirmTokenHash', 'abc', 'unsubscribeTokenHash', pg_temp.hex('u'), 'addressDigest', pg_temp.hex('a')))) = 'PT400 invalid_data',
  'a token digest that is not 32 bytes of hex must be refused');
select pg_temp.assert_pulse(pg_temp.refusal(format('select pg_temp.pulse(1, %L, null, %L, %L)',
    'f1300000-0000-4000-8000-000000000001', 'pulse_subscribe', jsonb_build_object('email', 'pat@example.org',
      'frequency', 'daily', 'confirmTokenHash', pg_temp.hex('c'), 'unsubscribeTokenHash', pg_temp.hex('u'),
      'addressDigest', pg_temp.hex('a')))) = 'PT400 invalid_data',
  'an unknown frequency must be refused');
select pg_temp.assert_pulse(pg_temp.refusal(format('select pg_temp.subscribe(5, %L, null, %L, %L)',
    'f1300000-0000-4000-8000-000000000003', 'bo@example.org', 'bo')) = 'PT409 listing_required',
  'a project with no listing public must not be subscribed to');

-- 3. Pat subscribes; the address waits for its confirmation and a second request within a minute is refused.
select pg_temp.assert_pulse(r->>'status' = 'pending' and r->>'email' = 'pat@example.org' and (r->>'sendConfirmation')::boolean
    and (r->>'hasListings')::boolean, 'a subscription must wait for its confirmation, with the address made lower case')
  from pg_temp.subscribe(1, 'f1300000-0000-4000-8000-000000000001', null, '  Pat@Example.ORG ', 'pat') r;
select pg_temp.assert_pulse(pg_temp.refusal(format('select pg_temp.subscribe(1, %L, null, %L, %L)',
    'f1300000-0000-4000-8000-000000000001', 'pat@example.org', 'pat-again')) = 'PT429 rate_limited',
  'a second confirmation within a minute must be refused');
select pg_temp.assert_pulse(pg_temp.pulse(1, 'f1300000-0000-4000-8000-000000000001', null, 'pulse_state', '{}')->>'status' = 'pending',
  'Pat must see the subscription waiting');
-- 4. The confirmation link: an unknown token finds nothing, the right one confirms once.
select pg_temp.assert_pulse(weave_workspace.pulse_confirm(pg_temp.digest('confirm:nobody'))->>'status' = 'not_found',
  'an unknown confirmation must find nothing');
select pg_temp.assert_pulse(pg_temp.refusal('select weave_workspace.pulse_confirm(''\x00''::bytea)') = 'PT400 invalid_data',
  'a digest that is not 32 bytes must be refused');
select pg_temp.assert_pulse(r->>'status' = 'confirmed' and r->>'projectUri' like 'at://did:plc:patp%', 'the right link must confirm')
  from weave_workspace.pulse_confirm(pg_temp.digest('confirm:pat')) r;
select pg_temp.assert_pulse(weave_workspace.pulse_confirm(pg_temp.digest('confirm:pat'))->>'status' = 'not_found',
  'a confirmation link must work once');
-- The same confirmed address only changes the frequency, and asks for no email, even within the minute.
select pg_temp.assert_pulse(r->>'status' = 'subscribed' and not (r->>'sendConfirmation')::boolean,
  'resubscribing the confirmed address must not send a confirmation')
  from pg_temp.subscribe(1, 'f1300000-0000-4000-8000-000000000001', null, 'pat@example.org', 'pat-same') r;
select pg_temp.assert_pulse(pg_temp.pulse(1, 'f1300000-0000-4000-8000-000000000001', null, 'pulse_frequency',
    '{"frequency":"monthly"}')->>'frequency' = 'monthly', 'the frequency must change');
select pg_temp.assert_pulse(pg_temp.refusal(format('select pg_temp.pulse(3, %L, %L, %L, %L)', 'f1300000-0000-4000-8000-000000000002',
    'member', 'pulse_frequency', '{"frequency":"weekly"}')) = 'PT404 not_found', 'there is no frequency to change without a subscription');
select pg_temp.pulse(1, 'f1300000-0000-4000-8000-000000000001', null, 'pulse_frequency', '{"frequency":"weekly"}');
reset role;
select pg_temp.assert_pulse((select count(*) from private.weave_pulse_confirm_sends
    where user_id = 'f1100000-0000-4000-8000-000000000001') = 1, 'only the confirmation sent must be counted');

-- 5. Three confirmations a day to one address, from anyone, and a hundred an hour in all.
insert into private.weave_pulse_confirm_sends(user_id, address_digest)
  select 'f1100000-0000-4000-8000-000000000005', pg_temp.digest('address:victim@example.org') from generate_series(1, 3);
set local role weave_workspace_runtime;
select pg_temp.assert_pulse(pg_temp.refusal(format('select pg_temp.subscribe(3, %L, %L, %L, %L)',
    'f1300000-0000-4000-8000-000000000002', 'member', 'Victim@example.org', 'ed-victim')) = 'PT429 rate_limited',
  'a fourth confirmation to one address in a day must be refused, whoever asks');
reset role;
insert into private.weave_pulse_confirm_sends(user_id, address_digest)
  select 'f1100000-0000-4000-8000-000000000005', pg_temp.digest('address:' || n) from generate_series(1, 97) n;
set local role weave_workspace_runtime;
select pg_temp.assert_pulse(pg_temp.refusal(format('select pg_temp.subscribe(3, %L, %L, %L, %L)',
    'f1300000-0000-4000-8000-000000000002', 'member', 'ed@example.org', 'ed-busy')) = 'PT429 rate_limited',
  'a hundred and first confirmation in an hour must be refused');
reset role;
delete from private.weave_pulse_confirm_sends where user_id = 'f1100000-0000-4000-8000-000000000005';
select pg_temp.assert_pulse(not exists(select from private.weave_pulse_confirm_sends c join pg_temp.people p on p.user_id = c.user_id
    where convert_from(c.address_digest, 'LATIN1') ~ '@'), 'the counter keeps digests, not addresses');

-- Ed, an editor whose Certified membership the server confirmed, subscribes and confirms. Dana's pending
-- confirmation expires: following it then deletes the address.
set local role weave_workspace_runtime;
select pg_temp.subscribe(3, 'f1300000-0000-4000-8000-000000000002', 'member', 'ed@example.org', 'ed');
select weave_workspace.pulse_confirm(pg_temp.digest('confirm:ed'));
select pg_temp.subscribe(2, 'f1300000-0000-4000-8000-000000000002', 'admin', 'dana@example.org', 'dana');
reset role;
update private.weave_pulse_subscriptions set confirm_expires_at = clock_timestamp() - interval '1 second'
  where user_id = 'f1100000-0000-4000-8000-000000000002';
set local role weave_workspace_runtime;
select pg_temp.assert_pulse(weave_workspace.pulse_confirm(pg_temp.digest('confirm:dana'))->>'status' = 'expired',
  'an expired confirmation must say so');
reset role;
select pg_temp.assert_pulse(not exists(select from private.weave_pulse_subscriptions where email = 'dana@example.org'),
  'an expired confirmation must take its address with it');
-- At most five confirmation emails an hour for one person, across all their projects and addresses.
insert into private.weave_pulse_confirm_sends(user_id, address_digest)
  select 'f1100000-0000-4000-8000-000000000002', pg_temp.digest('address:other' || n || '@example.org') from generate_series(1, 4) n;
set local role weave_workspace_runtime;
select pg_temp.assert_pulse(pg_temp.refusal(format('select pg_temp.subscribe(2, %L, %L, %L, %L)',
    'f1300000-0000-4000-8000-000000000002', 'admin', 'dana@example.net', 'dana-flood')) = 'PT429 rate_limited',
  'a sixth confirmation in an hour must be refused');
reset role;
delete from private.weave_pulse_confirm_sends where user_id = 'f1100000-0000-4000-8000-000000000002';

-- 6. The daily run. Due: confirmed subscriptions whose subscriber can still publish and whose project has a listing.
set local role weave_pulse_job;
create temp table due on commit drop as select jsonb_array_elements(private.weave_pulse_due(50)) d;
select pg_temp.assert_pulse((select count(*) from due) = 2
    and (select count(*) from due where d->>'workspaceId' = 'f1300000-0000-4000-8000-000000000001') = 1
    and (select count(*) from due where d->>'workspaceId' = 'f1300000-0000-4000-8000-000000000002') = 1,
  'Pat''s and Ed''s subscriptions must be due, and nothing pending');
select pg_temp.assert_pulse((select extract(isodow from (d->>'week')::date) from due limit 1) = 1, 'a week starts on Monday');
select pg_temp.assert_pulse(jsonb_array_length(i->'listings') = 2 and i->'shortlist' ? 'groups'
    and not (i::text ~ 'example\.org'), 'a pulse''s inputs must be public, with the two public listings and no address')
  from private.weave_pulse_inputs((select (d->>'subscriptionId')::uuid from due
    where d->>'workspaceId' = 'f1300000-0000-4000-8000-000000000001')) i;
-- The payload is checked: only partners, funds and the partners' keys, and no listings of the composer's own.
select pg_temp.assert_pulse(pg_temp.refusal(format('select private.weave_pulse_enqueue(%L, %L, %L)',
    (select d->>'subscriptionId' from due where d->>'workspaceId' = 'f1300000-0000-4000-8000-000000000001'),
    p, pg_temp.digest('accurate:pat'))) = 'PT400 invalid_data', 'the payload ' || p || ' must be refused')
  from unnest(array['[]', '{"partners":[],"funds":[]}', '{"partners":[],"funds":[],"partnerKeys":[],"listings":[]}',
    '{"partners":[1,2,3,4,5,6],"funds":[],"partnerKeys":[]}', '{"partners":[],"funds":[],"partnerKeys":[3]}']) p;
select pg_temp.assert_pulse(r->>'status' = 'queued', 'Pat''s pulse must be queued')
  from private.weave_pulse_enqueue((select (d->>'subscriptionId')::uuid from due
    where d->>'workspaceId' = 'f1300000-0000-4000-8000-000000000001'),
    '{"partners":[{"projectName":"Fictional partner"}],"funds":[],"partnerKeys":["at://did:plc:x/k/1"]}', pg_temp.digest('accurate:pat')) r;
-- An empty week is recorded, so the run does not compose it again; nothing is queued for it.
select pg_temp.assert_pulse(r->>'status' = 'empty', 'an empty week must be recorded')
  from private.weave_pulse_enqueue((select (d->>'subscriptionId')::uuid from due
    where d->>'workspaceId' = 'f1300000-0000-4000-8000-000000000002'), null, null) r;
select pg_temp.assert_pulse(jsonb_array_length(private.weave_pulse_due(50)) = 0, 'nothing must be due twice in a week');
select pg_temp.assert_pulse(private.weave_pulse_enqueue((select (d->>'subscriptionId')::uuid from due
    where d->>'workspaceId' = 'f1300000-0000-4000-8000-000000000001'),
    '{"partners":[],"funds":[],"partnerKeys":[]}', pg_temp.digest('accurate:pat-twice'))->>'status' = 'not_due',
  'a second pulse in the same week must not be queued');
reset role;
select pg_temp.assert_pulse((select jsonb_array_length(payload->'listings') = 2 and payload->'listings' @> '[{"title":"Seed swap"}]'
    from private.weave_pulse_outbox), 'Platform must name the listings a pulse may confirm');

-- 7. Sending: a claim leases the row and carries the address; the result is recorded once.
set local role weave_pulse_job;
create temp table claimed on commit drop as select jsonb_array_elements(private.weave_pulse_claim(10)) c;
select pg_temp.assert_pulse((select count(*) from claimed) = 1 and (select c->>'email' from claimed) = 'pat@example.org'
    and (select c->>'unsubscribeTokenHash' from claimed) = pg_temp.hex('unsubscribe:1:f1300000-0000-4000-8000-000000000001'),
  'one pulse must be claimed, with its address and its unsubscribe digest');
select pg_temp.assert_pulse(jsonb_array_length(private.weave_pulse_claim(10)) = 0, 'a leased pulse must not be claimed twice');
select pg_temp.assert_pulse(pg_temp.refusal(format('select private.weave_pulse_result(%L, null, null)',
    (select c->>'outboxId' from claimed))) = 'PT400 invalid_data', 'a result must be a message ID or a failure');
select pg_temp.assert_pulse(private.weave_pulse_result((select (c->>'outboxId')::uuid from claimed), 'msg_fixture_1', null)->>'status'
  = 'recorded', 'the send must be recorded');
select pg_temp.assert_pulse(private.weave_pulse_result((select (c->>'outboxId')::uuid from claimed), 'msg_fixture_2', null)->>'status'
  = 'not_sending', 'a result must be recorded once');
reset role;
-- A lease that ran out mid-send may have been delivered: it is marked unknown and never sent again.
insert into private.weave_pulse_outbox(subscription_id, week, payload, accurate_token_hash, status, attempts, lease_until)
  select id, private.weave_pulse_week() - 7, '{"listings":[]}', pg_temp.digest('accurate:pat-lost'), 'sending', 1,
    clock_timestamp() - interval '1 minute'
  from private.weave_pulse_subscriptions where user_id = 'f1100000-0000-4000-8000-000000000001';
set local role weave_pulse_job;
select pg_temp.assert_pulse(jsonb_array_length(private.weave_pulse_claim(10)) = 0, 'a lost send must not be claimed again');
reset role;
select pg_temp.assert_pulse((select status = 'failed' and failure_code = 'send_unknown' and attempts = 3 from private.weave_pulse_outbox
    where accurate_token_hash = pg_temp.digest('accurate:pat-lost')), 'a lost send must be marked unknown');
delete from private.weave_pulse_outbox where accurate_token_hash = pg_temp.digest('accurate:pat-lost');

-- 8. "Still accurate" confirms the listings the pulse showed, once, and never changes whether one is public.
set local role weave_workspace_runtime;
select pg_temp.assert_pulse(weave_workspace.pulse_accurate(pg_temp.digest('accurate:nobody'))->>'status' = 'not_found',
  'an unknown link must find nothing');
select pg_temp.assert_pulse(r->>'status' = 'confirmed' and (r->>'confirmed')::int = 2 and (r->>'changed')::int = 0,
  'both listings must be confirmed') from weave_workspace.pulse_accurate(pg_temp.digest('accurate:pat')) r;
select pg_temp.assert_pulse(weave_workspace.pulse_accurate(pg_temp.digest('accurate:pat'))->>'status' = 'already_confirmed',
  'a link must confirm once');
reset role;
select pg_temp.assert_pulse((select count(*) from weave_workspace.support_listings
    where workspace_id = 'f1300000-0000-4000-8000-000000000001' and confirmed_at is not null and status = 'published') = 2
  and (select status from weave_workspace.support_listings where entry_id = 'f1400000-0000-4000-8000-000000000003') = 'withdrawn',
  'confirming must leave every listing as public or withdrawn as it was');
-- A listing published again starts unconfirmed.
update weave_workspace.support_listings set cid = 'b' || repeat('e', 58) where entry_id = 'f1400000-0000-4000-8000-000000000001';
select pg_temp.assert_pulse((select confirmed_at from weave_workspace.support_listings
    where entry_id = 'f1400000-0000-4000-8000-000000000001') is null, 'a new publication must start unconfirmed');

-- 9. Ed's grant is suspended: nothing is due or sent for him, his links stop working, and the prune deletes his address.
update private.weave_pulse_subscriptions set last_composed_at = null where user_id = 'f1100000-0000-4000-8000-000000000003';
-- A group subscriber not checked against Certified for 90 days gets nothing, until they open the project again.
update private.weave_pulse_subscriptions set authority_checked_at = clock_timestamp() - interval '91 days'
  where user_id = 'f1100000-0000-4000-8000-000000000003';
set local role weave_pulse_job;
select pg_temp.assert_pulse(jsonb_array_length(private.weave_pulse_due(50)) = 0, 'an unchecked group subscriber must not be due');
reset role;
set local role weave_workspace_runtime;
select pg_temp.pulse(3, 'f1300000-0000-4000-8000-000000000002', 'member', 'pulse_state', '{}');
reset role;
set local role weave_pulse_job;
select pg_temp.assert_pulse(jsonb_array_length(private.weave_pulse_due(50)) = 1, 'opening the project again must make the subscriber due');
reset role;
insert into private.weave_pulse_outbox(subscription_id, week, payload, accurate_token_hash, status)
  select id, private.weave_pulse_week() - 7, '{"listings":[]}', pg_temp.digest('accurate:ed'), 'queued'
  from private.weave_pulse_subscriptions where user_id = 'f1100000-0000-4000-8000-000000000003';
update weave_workspace.access_grants set suspended_at = clock_timestamp(), suspension_reason = 'revoked'
  where user_id = 'f1100000-0000-4000-8000-000000000003';
set local role weave_pulse_job;
select pg_temp.assert_pulse(jsonb_array_length(private.weave_pulse_due(50)) = 0, 'a suspended editor''s pulse must not be due');
select pg_temp.assert_pulse(jsonb_array_length(private.weave_pulse_claim(10)) = 0, 'a suspended editor''s pulse must not be sent');
reset role;
select pg_temp.assert_pulse((select status = 'dropped' and failure_code = 'subscription_lapsed' from private.weave_pulse_outbox o
    join private.weave_pulse_subscriptions s on s.id = o.subscription_id where s.user_id = 'f1100000-0000-4000-8000-000000000003'),
  'a lapsed subscription''s queued pulse must be dropped unsent');
update private.weave_pulse_outbox set status = 'sent' where accurate_token_hash = pg_temp.digest('accurate:ed');
set local role weave_workspace_runtime;
select pg_temp.assert_pulse(weave_workspace.pulse_accurate(pg_temp.digest('accurate:ed'))->>'status' = 'lapsed',
  'a lapsed subscriber''s link must not confirm');
reset role;
set local role weave_pulse_job;
select pg_temp.assert_pulse((private.weave_pulse_prune()->>'lapsed')::int = 1, 'the prune must delete the lapsed subscription');
reset role;
select pg_temp.assert_pulse(not exists(select from private.weave_pulse_subscriptions where email = 'ed@example.org')
  and not exists(select from private.weave_pulse_outbox where accurate_token_hash = pg_temp.digest('accurate:ed')),
  'a lapsed address and its pulses must be gone');

-- 10. Frequencies: due once per week, fortnight or four weeks.
select pg_temp.assert_pulse(private.weave_pulse_is_due(f, (private.weave_pulse_week() - d)::timestamp at time zone 'UTC') = due,
    f || ' composed ' || d || ' days before the week must ' || case when due then '' else 'not ' end || 'be due')
  from (values ('weekly', 0, false), ('weekly', 1, true), ('fortnightly', 7, false), ('fortnightly', 8, true),
    ('monthly', 21, false), ('monthly', 22, true)) c(f, d, due);

-- 11. Unsubscribing: by the link with no session, which says the same for any token, or signed in.
set local role weave_workspace_runtime;
select pg_temp.assert_pulse(weave_workspace.pulse_unsubscribe(pg_temp.digest('unsubscribe:nobody'))->>'status' = 'not_found',
  'an unknown unsubscribe link must say it found nothing');
reset role;
-- After a change of token key, the run stores the new digest: the old link finds nothing and the new one works.
create temp table pat_subscription on commit drop as
  select id from private.weave_pulse_subscriptions where user_id = 'f1100000-0000-4000-8000-000000000001';
grant select on pat_subscription to weave_pulse_job;
set local role weave_pulse_job;
select pg_temp.assert_pulse(private.weave_pulse_rekey((select id from pat_subscription), pg_temp.digest('unsubscribe:pat-rotated'))
  ->>'status' = 'rekeyed', 'the run must store a new unsubscribe digest');
reset role;
set local role weave_workspace_runtime;
select pg_temp.assert_pulse(weave_workspace.pulse_unsubscribe(pg_temp.digest('unsubscribe:1:f1300000-0000-4000-8000-000000000001'))
  ->>'status' = 'not_found', 'the old link must find nothing after a change of key');
select pg_temp.assert_pulse(weave_workspace.pulse_unsubscribe(pg_temp.digest('unsubscribe:pat-rotated'))
  ->>'status' = 'unsubscribed', 'Pat''s link must unsubscribe');
reset role;
select pg_temp.assert_pulse(not exists(select from private.weave_pulse_subscriptions where email = 'pat@example.org')
  and not exists(select from private.weave_pulse_outbox), 'unsubscribing must delete the address and its pulses');
-- Signed in, a subscriber who can no longer publish still ends their own subscription.
set local role weave_workspace_runtime;
select pg_temp.subscribe(2, 'f1300000-0000-4000-8000-000000000002', 'admin', 'dana@example.org', 'dana-2');
reset role;
update weave_workspace.access_grants set access_role = 'viewer' where user_id = 'f1100000-0000-4000-8000-000000000002';
set local role weave_workspace_runtime;
select pg_temp.assert_pulse(pg_temp.pulse(2, 'f1300000-0000-4000-8000-000000000002', 'admin', 'pulse_unsubscribe', '{}')->>'status'
  = 'none', 'a subscriber must be able to end their own subscription');
reset role;
select pg_temp.assert_pulse(not exists(select from private.weave_pulse_subscriptions), 'no address may remain');

-- 12. A subscription goes with its project link.
set local role weave_workspace_runtime;
select pg_temp.subscribe(1, 'f1300000-0000-4000-8000-000000000001', null, 'pat@example.org', 'pat-3');
reset role;
delete from weave_workspace.support_listings where workspace_id = 'f1300000-0000-4000-8000-000000000001';
delete from weave_workspace.project_links where id = 'f1300000-0000-4000-8000-000000000001';
select pg_temp.assert_pulse(not exists(select from private.weave_pulse_subscriptions), 'a subscription must go with its project link');
select pg_temp.assert_pulse((select count(*) from weave_workspace.support_listings where status = 'published') = 1,
  'the pulse must never have withdrawn a listing');

rollback;
