import assert from "node:assert/strict";
import { once } from "node:events";
import { after, test } from "node:test";
import { randomUUID } from "node:crypto";
import { createLocalServer } from "../scripts/lib/local-server.js";

const server = createLocalServer();
server.listen(0, "127.0.0.1");
await once(server, "listening");
const base = `http://127.0.0.1:${server.address().port}`;
after(async () => {
  server.closeAllConnections();
  await new Promise((resolve) => server.close(resolve));
});
const get = (path, cookie) =>
  fetch(base + path, { headers: cookie ? { cookie } : {} });
const post = (path, body, cookie, extra = {}) =>
  fetch(base + path, {
    method: "POST",
    headers: {
      Origin: base,
      "Content-Type": "application/json",
      ...(cookie ? { cookie } : {}),
      ...extra,
    },
    body: JSON.stringify(body),
  });
async function signIn() {
  await post("/api/admin", {
    action: "request-code",
    email: "steward@example.test",
  });
  const response = await post("/api/admin", {
    action: "verify-code",
    email: "steward@example.test",
    code: "123456",
  });
  assert.equal(response.status, 200);
  return response.headers.get("set-cookie").split(";")[0];
}
test("a public seed appears in the desk; hide/restore affects public reads with recorded history", async () => {
  const key = randomUUID(),
    text = "A synthetic vision for community forests";
  assert.equal(
    (
      await post("/api/seeds", { text, author: "Demo" }, null, {
        "Idempotency-Key": key,
      })
    ).status,
    200,
  );
  assert.equal(
    (
      await post("/api/seeds", { text, author: "Demo" }, null, {
        "Idempotency-Key": key,
      })
    ).status,
    200,
  );
  assert.equal(
    (
      await post("/api/seeds", { text: "Changed request" }, null, {
        "Idempotency-Key": key,
      })
    ).status,
    409,
  );
  const cookie = await signIn(),
    listing = await (
      await get("/api/admin?resource=seeds&search=community", cookie)
    ).json();
  assert.equal(listing.items.length, 1);
  const seed = listing.items[0];
  assert.equal(seed.publication_state, "published");
  const moderation = {
    action: "moderate",
    resource: "seeds",
    id: seed.id,
    revision: 1,
    state: "hidden",
    reason: "Synthetic moderation review",
  };
  assert.equal(
    (await post("/api/admin", { ...moderation, reason: "" }, cookie)).status,
    400,
  );
  assert.equal((await post("/api/admin", moderation)).status, 401);
  assert.equal(
    (
      await post("/api/admin", moderation, cookie, {
        Origin: "https://other.example.test",
      })
    ).status,
    403,
  );
  assert.equal((await post("/api/admin", moderation, cookie)).status, 200);
  assert.equal((await post("/api/admin", moderation, cookie)).status, 409);
  assert.ok(
    !(await (await get("/api/seeds")).json()).seeds.some(
      (s) => s.id === seed.id,
    ),
  );
  const detail = await (
    await get(`/api/admin?resource=content&kind=seeds&id=${seed.id}`, cookie)
  ).json();
  assert.equal(detail.history[0].action, "hidden");
  assert.equal(detail.history[0].reason, moderation.reason);
  assert.ok(detail.history[0].actor_id);
  assert.equal(
    (
      await post(
        "/api/admin",
        {
          ...moderation,
          revision: 2,
          state: "published",
          reason: "Reviewed and restored",
        },
        cookie,
      )
    ).status,
    200,
  );
  const publicRead = await get("/api/seeds");
  assert.equal(publicRead.headers.get("cache-control"), "no-store");
  assert.equal(
    (await publicRead.json()).seeds.filter((s) => s.id === seed.id).length,
    1,
  );
});
test("contribution creation is immediately public and repeatable; edits preserve hidden state", async () => {
  const cookie = await signIn(),
    members = await (await get("/api/admin?resource=members", cookie)).json();
  const organization = members.members.find(
      (m) => m.member_type === "organization",
    ),
    draft = members.members.find((m) => m.publication_state === "draft");
  const body = {
    action: "save-contribution",
    request_id: randomUUID(),
    payload: {
      title: "Synthetic orchard guide",
      description: "Community knowledge",
      tags: ["Orchards"],
      capital_forms: ["Intellectual"],
      contributor_ids: [organization.id, draft.id],
    },
  };
  const first = await post("/api/admin", body, cookie);
  assert.equal(first.status, 200);
  const { id } = await first.json();
  assert.equal((await post("/api/admin", body, cookie)).status, 200);
  const member = async (memberId) =>
    (await get("/api/admin?resource=member&id=" + memberId, cookie)).json();
  const credit = await member(draft.id);
  assert.ok(credit.member.first_contribution_at);
  assert.equal(credit.member.publication_state, "draft");
  assert.equal(credit.history.filter((e) => e.changes.source === "first_contribution_at").length, 1);
  assert.ok((await member(organization.id)).member.first_contribution_at);
  let published = (await (await get("/api/contributions")).json())
    .contributions;
  assert.equal(published.filter((c) => c.id === id).length, 1);
  assert.deepEqual(published.find((c) => c.id === id).contributors, [
    { id: organization.id, name: organization.name },
  ]);
  assert.equal(
    (
      await post(
        "/api/admin",
        {
          ...body,
          payload: { ...body.payload, title: "Changed identity payload" },
        },
        cookie,
      )
    ).status,
    409,
  );
  assert.equal(
    (
      await post(
        "/api/admin",
        {
          action: "moderate",
          resource: "contributions",
          id,
          revision: 1,
          state: "hidden",
          reason: "Check license",
        },
        cookie,
      )
    ).status,
    200,
  );
  assert.equal(
    (
      await post(
        "/api/admin",
        {
          ...body,
          request_id: randomUUID(),
          id,
          revision: 2,
          payload: { ...body.payload, title: "Revised orchard guide" },
        },
        cookie,
      )
    ).status,
    200,
  );
  published = (await (await get("/api/contributions")).json()).contributions;
  assert.ok(!published.some((c) => c.id === id));
  const detail = await (
    await get(`/api/admin?resource=content&kind=contributions&id=${id}`, cookie)
  ).json();
  assert.equal(detail.item.publication_state, "hidden");
  assert.equal(detail.item.revision, 3);
  assert.equal((await member(draft.id)).member.first_contribution_at, credit.member.first_contribution_at);
  assert.equal(detail.history.length, 3);
  assert.equal(
    (
      await post(
        "/api/admin",
        {
          action: "moderate",
          resource: "contributions",
          id,
          revision: 3,
          state: "published",
          reason: "License checked",
        },
        cookie,
      )
    ).status,
    200,
  );
  assert.ok(
    (await (await get("/api/contributions")).json()).contributions.some(
      (c) => c.title === "Revised orchard guide",
    ),
  );
});
test("individual applications prefill the same private draft before and after approval", async () => {
  const body = {
    "full-name": "Synthetic new member",
    email: "applicant@example.test",
    "applicant-type": "individual",
    "preferred-contact": "Signal @synthetic",
    location: "River valley",
    website: "https://example.test/garden",
    "contribution-area": ["knowledge-sharing", "other", "communications"],
    "contribution-area-other": "Private free text",
    "regen-relationship": "Private story",
    "closing-notes": "Private original answer",
  };
  const headers = { "Idempotency-Key": randomUUID() };
  for (const contact of [[], "x".repeat(301)]) {
    const invalid = { ...body, "preferred-contact": contact };
    assert.equal((await post("/api/apply", invalid, null, headers)).status, 400);
  }
  assert.equal(
    (await post("/api/apply", { ...body, "applicant-type": "organization" }, null, headers)).status,
    400,
  );
  assert.equal((await post("/api/apply", body, null, headers)).status, 200);
  assert.equal((await post("/api/apply", body, null, headers)).status, 200);
  const cookie = await signIn(),
    queue = await (
      await get(
        "/api/admin?resource=applications&search=Synthetic%20new",
        cookie,
      )
    ).json();
  assert.equal(queue.total, 1);
  assert.equal(queue.applications[0].applicant_type, "individual");
  assert.doesNotMatch(
    JSON.stringify(queue),
    /Private original answer|applicant@example.test|Signal/,
  );
  const privateRead = await (
    await get(
      `/api/admin?resource=application&id=${queue.applications[0].id}`,
      cookie,
    )
  ).json();
  const { application, draft } = privateRead;
  assert.equal(privateRead.profile, null);
  const publicBefore = await (await get("/api/members")).json();
  assert.ok(!publicBefore.members.some((m) => m.name === body["full-name"]));
  assert.deepEqual(application.original_answers, body);
  assert.deepEqual(draft, {
    name: body["full-name"],
    member_type: "individual",
    location: body.location,
    website: body.website,
    contribution_areas: ["Knowledge sharing", "Communications"],
  });
  const approve = {
    action: "review-application",
    request_id: randomUUID(),
    id: application.id,
    revision: application.revision,
    state: "approved",
    reason: "Council consent",
    applicant_message: "",
  };
  const decision = await post("/api/admin", approve, cookie);
  assert.equal(decision.status, 200);
  assert.deepEqual(await (await post("/api/admin", approve, cookie)).json(), await decision.json());
  const details = await (await get(`/api/admin?resource=application&id=${application.id}`, cookie)).json();
  assert.equal(details.application.revision, 2);
  assert.deepEqual(details.application.original_answers, body);
  assert.equal(details.profile.id, details.application.member_id);
  assert.equal(details.profile.publication_state, "draft");
  assert.equal(details.profile.membership_status, "unconfirmed");
  for (const key of Object.keys(draft)) assert.deepEqual(details.profile[key], draft[key]);
  assert.doesNotMatch(JSON.stringify(details.profile), /Private|Signal|applicant@/);
  const directory = await (await get("/api/admin?resource=members", cookie)).json();
  assert.equal(directory.members.filter((m) => m.name === body["full-name"]).length, 1);
  assert.ok(
    !(await (await get("/api/members")).json()).members.some(
      (m) => m.name === body["full-name"],
    ),
  );
});

test("duplicate hints are private, and approvals require review or an explicit link", async () => {
  const cookie = await signIn();
  const body = {
    "full-name": "Alex   ROWAN",
    email: "RIVER@example.test",
    website: "http://www.example.test/",
    "contribution-area": "Communications, Knowledge sharing, private",
  };
  const submitted = await post("/api/apply", body);
  assert.deepEqual(await submitted.json(), { ok: true });
  const list = await (await get("/api/admin?resource=applications", cookie)).json();
  assert.doesNotMatch(JSON.stringify(list), /matches|@example.test/);
  const { id } = list.applications.find((a) => a.display_name === body["full-name"]);
  const url = "/api/admin?resource=application&id=" + id;
  const detail = await (await get(url, cookie)).json();
  const match = detail.matches.find((row) => row.kind === "profile");
  assert.equal(match.name, "River Morgan");
  assert.deepEqual(match.reasons, ["website", "email"]);
  assert.ok(detail.matches.some((row) => row.kind === "application" && row.name === "Alex Rowan"));
  assert.doesNotMatch(JSON.stringify(detail.matches), /@|synthetic_river|constraints/);
  assert.deepEqual(detail.draft.contribution_areas, ["Knowledge sharing", "Communications"]);
  const approve = {
    action: "review-application",
    request_id: randomUUID(),
    id,
    revision: 1,
    state: "approved",
    reason: "Council consent",
    applicant_message: "",
  };
  const blocked = await post("/api/admin", approve, cookie);
  assert.equal(blocked.status, 409);
  assert.equal((await blocked.json()).error, "profile_review_required");
  assert.equal((await post("/api/admin", { ...approve, reviewed_profile_ids: ["invalid"] }, cookie)).status, 400);
  assert.equal((await post("/api/admin", { ...approve, reviewed_profile_ids: [randomUUID()] }, cookie)).status, 409);
  const checked = { ...approve, reviewed_profile_ids: [match.id] };
  assert.equal((await post("/api/admin", checked, cookie)).status, 200);
  assert.equal((await post("/api/admin", checked, cookie)).status, 200);
  const after = await (await get(url, cookie)).json();
  assert.notEqual(after.profile.id, match.id);
  assert.equal(after.application.revision, 2);
  assert.equal(after.profile.publication_state, "draft");
  assert.deepEqual(after.matches, []);
});

test("ordered links survive drafts, publish and removal, rejecting malformed or duplicate resources", async () => {
  const cookie = await signIn();
  const send = (links, item, action = "publish-contribution") =>
    post("/api/admin", { action, ...item, request_id: randomUUID(),
      payload: { title: "Resource links", links } }, cookie);
  const one = { label: "Read", url: "https://example.org" };
  const two = { label: "Download", url: "https://example.org/file?x=1&y=2#notes" };
  for (const links of [
    null, {}, [null], [{ ...one, label: " " }], [one, { ...one, url: one.url + "/" }],
    ...["javascript:alert(1)", "data:text/html,bad", "//example.org", "https://user@example.org",
      "https://", "https://ex ample.org"].map((url) => [{ ...one, url }]),
  ]) assert.equal((await send(links)).status, 400);
  const first = await (await send([one, two])).json();
  const listed = async () => (await (await get("/api/contributions")).json()).contributions
    .find((c) => c.id === first.id).links;
  assert.deepEqual(await listed(), [one, two]);
  const draft = await (await send([two, one], first, "save-contribution-draft")).json();
  assert.deepEqual(await listed(), [one, two]);
  const read = await (await get("/api/admin?resource=content&kind=contributions&id=" + first.id, cookie)).json();
  assert.deepEqual(read.item.draft_payload.links, [two, one]);
  assert.equal((await send(undefined, draft)).status, 409);
  const published = await (await send([two, one], draft)).json();
  assert.deepEqual(await listed(), [two, one]);
  assert.equal((await send([], published)).status, 200);
  assert.deepEqual(await listed(), []);
});

test("private drafts survive reload, never credit members early, and only publish on review", async () => {
  const cookie = await signIn();
  const member = (await (await get("/api/admin?resource=members", cookie)).json()).members.find(
    (m) => m.name === "Demo Gardener"
  );
  const credited = async () =>
    (await (await get("/api/admin?resource=member&id=" + member.id, cookie)).json()).member
      .first_contribution_at;
  const draft = {
    action: "save-contribution-draft",
    request_id: randomUUID(),
    payload: {
      title: "Private field notes",
      contributor_ids: [member.id],
      capital_forms: ["Living", "Social"],
    },
  };
  const send = (data) => post("/api/admin", data, cookie);
  const list = async () => (await (await get("/api/contributions")).json()).contributions;
  assert.equal((await post("/api/admin", draft)).status, 401);
  const first = await (await send(draft)).json();
  assert.ok(first.id);
  assert.deepEqual(await (await send(draft)).json(), first);
  assert.equal((await send({ ...draft, action: "save-contribution" })).status, 409);
  assert.equal(
    (
      await send({
        ...draft,
        request_id: randomUUID(),
        payload: { ...draft.payload, contributor_ids: [randomUUID()] },
      })
    ).status,
    400
  );
  assert.ok(!(await list()).some((c) => c.id === first.id));
  const read = async () =>
    await (
      await get("/api/admin?resource=content&kind=contributions&id=" + first.id, cookie)
    ).json();
  const saved = await read();
  assert.equal(saved.item.draft_payload.title, draft.payload.title);
  assert.deepEqual(saved.contributor_ids, []);
  assert.ok(!(await credited()));
  assert.equal(
    (
      await send({
        ...first,
        resource: "contributions",
        action: "moderate",
        state: "published",
        reason: "test",
      })
    ).status,
    400
  );
  const legacy = { ...draft, ...first, request_id: randomUUID(), action: "save-contribution" };
  assert.equal((await send(legacy)).status, 409);
  const publish = { ...legacy, request_id: randomUUID(), action: "publish-contribution" };
  const live = await (await send(publish)).json();
  assert.equal(live.revision, 2);
  assert.ok(await credited());
  const revision = {
    ...draft,
    ...live,
    request_id: randomUUID(),
    payload: { title: "Next edition", contributor_ids: [] },
  };
  const next = await (await send(revision)).json();
  assert.equal(next.revision, 3);
  assert.equal((await send({ ...revision, request_id: randomUUID() })).status, 409);
  const publicItem = (await list()).find((c) => c.id === first.id);
  assert.equal(publicItem.title, draft.payload.title);
  assert.equal(publicItem.contributors[0].id, member.id);
  assert.ok(!JSON.stringify(publicItem).includes("Next edition"));
  assert.equal((await send({ ...legacy, ...next, request_id: randomUUID() })).status, 409);
  const result = await (
    await send({ ...revision, ...next, action: "publish-contribution", request_id: randomUUID() })
  ).json();
  assert.equal(result.revision, 4);
  assert.deepEqual(
    (await read()).history.map((e) => e.action),
    ["draft_saved", "published", "draft_saved", "updated"]
  );
  assert.equal((await read()).item.draft_payload, null);
  assert.equal((await list()).find((c) => c.id === first.id).title, "Next edition");
});
