import { randomUUID } from "node:crypto";
import { AdminError } from "../../api/_lib/steward-data.js";
import { membershipFixtures } from "./membership-fixtures.js";

// Local-only provider. This module is never imported by production handlers.
export function createStewardFixtures({
  now = Date.now,
  retryFailure = false,
} = {}) {
  const ids = {
    application: "10000000-0000-4000-8000-000000000001",
    person: "20000000-0000-4000-8000-000000000001",
    organization: "20000000-0000-4000-8000-000000000002",
  };
  const applications = [
    {
      id: ids.application,
      display_name: "River Morgan",
      applicant_type: "individual",
      email: "river@example.test",
      submitted_at: "2026-10-28T10:00:00Z",
      review_state: "pending",
      cohort: "Autumn 2026",
      nominator: "Demo Gardener",
      revision: 1,
      answers_schema_version: 1,
      member_id: ids.person,
      original_answers: {
        "regen-relationship":
          "I help neighbours restore their watershed. This original answer is private.",
        "values-resonance":
          "Care for place, shared learning, and accountable decisions.",
        "meaningful-participation": "Monthly seed-sharing sessions.",
        constraints: "Private demo answer: limited availability in winter.",
        telegram: "@synthetic_river",
        "closing-notes": "All names and answers in this demo are invented.",
      },
    },
    {
      id: "10000000-0000-4000-8000-000000000002",
      display_name: "Watershed Collective",
      applicant_type: "organization",
      email: "collective@example.test",
      submitted_at: "2026-10-27T12:00:00Z",
      review_state: "pending",
      cohort: "Autumn 2026",
      nominator: "Demo Community Garden",
      revision: 1,
      answers_schema_version: 1,
      member_id: null,
      original_answers: {
        "org-rep": "Sam, community facilitator",
        "org-description":
          "A synthetic group working on watershed restoration.",
        "governance-consent": "questions",
        "closing-notes": "We would like to understand the council process.",
      },
    },
    {
      id: "10000000-0000-4000-8000-000000000003",
      display_name: "Alex Rowan",
      applicant_type: "individual",
      email: "alex@example.test",
      submitted_at: "2026-10-26T09:00:00Z",
      review_state: "pending",
      cohort: "Autumn 2026",
      nominator: null,
      revision: 1,
      answers_schema_version: 1,
      member_id: null,
      original_answers: {
        "capital-contribution": "A community library of practical tools.",
      },
    },
  ];
  const members = [
    {
      id: ids.person,
      name: "River Morgan",
      member_type: "individual",
      publication_state: "draft",
      location: "Example watershed",
      summary: "A curated demonstration profile about community seed sharing.",
      website: "https://example.test",
      focus_areas: ["Ecological restoration"],
      contribution_areas: ["Knowledge sharing"],
    },
    {
      id: ids.organization,
      name: "Demo Community Garden",
      member_type: "organization",
      publication_state: "published",
      location: "Example bioregion",
      summary: "Growing local relationships through care for land.",
      website: null,
      focus_areas: ["Community building"],
      contribution_areas: ["Community facilitation"],
    },
  ];
  const relationships = {
    affiliations: [
      { member_id: ids.person, organization_id: ids.organization },
    ],
    contributions: [
      {
        id: "30000000-0000-4000-8000-000000000001",
        title: "Demo seed-sharing guide",
        publication_state: "draft",
      },
    ],
    contributionMembers: [
      {
        contribution_id: "30000000-0000-4000-8000-000000000001",
        member_id: ids.person,
      },
    ],
  };
  members.push({
    id: "20000000-0000-4000-8000-000000000003",
    name: "Demo Gardener",
    member_type: "individual",
    publication_state: "published",
    location: "Example bioregion",
    summary: "Synthetic public member.",
    website: null,
    focus_areas: [],
    contribution_areas: [],
  });
  const seeds = [
    {
      id: "40000000-0000-4000-8000-000000000001",
      text: "Demo vision: a thriving commons in every bioregion.",
      author: "Local demo",
      tags: ["Demo"],
      publication_state: "published",
      revision: 1,
      created_at: "2026-10-28T10:00:00Z",
    },
  ];
  relationships.contributions[0] = {
    ...relationships.contributions[0],
    description: "How neighbors can collect, store and exchange local seeds through a community library.",
    contribution_type: "Knowledge",
    stage: "Seed",
    tags: [],
    capital_forms: [],
    revision: 1,
    created_at: "2026-10-27T10:00:00Z",
  };
  relationships.contributions.push({
    id: "30000000-0000-4000-8000-000000000002",
    title: "Public demo guide",
    publication_state: "published",
    description: "Synthetic library entry.",
    tags: ["Demo"],
    capital_forms: ["Intellectual"],
    contribution_type: "Knowledge",
    stage: "Sprout",
    revision: 1,
    created_at: "2026-10-28T10:00:00Z",
  });
  relationships.contributionMembers.push({
    contribution_id: "30000000-0000-4000-8000-000000000002",
    member_id: members[2].id,
  });
  relationships.contributions.push({
    id: "30000000-0000-4000-8000-000000000003",
    title: "Community tool library",
    description: "Neighbors lend tools and share repair skills through a local workshop.",
    stage: "Sprout",
    contribution_type: "Infrastructure",
    capital_forms: ["Material", "Experiential", "Social"],
    tier: "Tier 2 · Member-Privileged",
    terms: "Members can reserve tools for one week.",
    tags: ["repair", "sharing"],
    publication_state: "hidden",
    revision: 1,
    created_at: "2026-10-26T10:00:00Z",
  });
  const events = [],
    requests = new Map(),
    quotas = new Map();
  const rows = (resource) =>
    resource === "seeds" ? seeds : relationships.contributions;
  const users = new Map([
    [
      "steward@example.test",
      { id: randomUUID(), email: "steward@example.test", active: true },
    ],
    [
      "visitor@example.test",
      { id: randomUUID(), email: "visitor@example.test", active: false },
    ],
  ]);
  const codes = new Map(),
    sessions = new Map();
  const contactMessages = [];
  const notifications = [
    {
      id: "50000000-0000-4000-8000-000000000001",
      application_id: ids.application,
      channel: "receipt",
      status: "failed",
      attempts: 1,
      provider_message_id: null,
      failure_code: "resend_authentication_failed",
      created_at: new Date(now() - 3600000).toISOString(),
      updated_at: new Date(now() - 1800000).toISOString(),
    },
    {
      id: "50000000-0000-4000-8000-000000000002",
      application_id: ids.application,
      channel: "steward",
      status: "sent",
      attempts: 1,
      provider_message_id: "60000000-0000-4000-8000-000000000001",
      failure_code: null,
      created_at: new Date(now() - 3600000).toISOString(),
      updated_at: new Date(now() - 1800000).toISOString(),
    },
    {
      id: "50000000-0000-4000-8000-000000000003",
      application_id: applications[1].id,
      channel: "receipt",
      status: "failed",
      attempts: 2,
      provider_message_id: null,
      failure_code: "notification_timeout",
      created_at: new Date(now() - 25 * 3600000).toISOString(),
      updated_at: new Date(now() - 24 * 3600000).toISOString(),
    },
  ];
  function retryBlock(job) {
    if (job.status === "sent" || job.provider_message_id) return "already_sent";
    if (job.status === "superseded") return "decision_superseded";
    if (Date.parse(job.created_at) <= now() - 86400000 + 60000)
      return "retry_window_expired";
    if (job.attempts >= 3) return "retry_limit_reached";
    if (job.status === "sending" && Date.parse(job.updated_at) > now() - 300000)
      return "notification_busy";
    if (!["pending", "failed", "skipped", "sending"].includes(job.status))
      return "manual_review_required";
    return null;
  }
  const mail = new Map();
  const membership = membershipFixtures({
    members,
    applications,
    relationships,
    now,
    notifications,
    decisionFailure: retryFailure,
  });
  return {
    ...membership,
    ids,
    setActive(email, active) {
      users.get(email).active = active;
    },
    async requestCode(email) {
      if (users.has(email))
        codes.set(email, { expires: now() + 600000, attempts: 0 });
    },
    async verifyCode(email, token) {
      const code = codes.get(email);
      if (
        !code ||
        code.expires <= now() ||
        ++code.attempts > 5 ||
        token !== "123456"
      )
        throw new AdminError(401, "invalid_code");
      codes.delete(email);
      const sessionToken = randomUUID();
      sessions.set(sessionToken, { email, expires: now() + 3600000 });
      return { token: sessionToken, expiresIn: 3600 };
    },
    async authorize(token) {
      const session = sessions.get(token);
      if (!session || session.expires <= now())
        throw new AdminError(401, "sign_in_required");
      const user = users.get(session.email);
      if (!user?.active) throw new AdminError(403, "steward_required");
      return { id: user.id, email: user.email };
    },
    async councilMail(token, p) {
      const actor = await this.authorize(token);
      if (p.op === "list")
        return {
          ready: true,
          audience: applications
            .filter(
              (a) =>
                a.applicant_type === "individual" &&
                ["approved", "legacy_active"].includes(a.review_state) &&
                !["paused", "ended"].includes(
                  members.find((m) => m.id === a.member_id)?.membership_status
                )
            )
            .map((a) => {
              const member = members.find((m) => m.id === a.member_id);
              const missing = member ? ["welcomed", "profile_reviewed", "first_contribution"]
                .filter((key) => !member[key + "_at"]) : [];
              const filters = missing.length ? ["all", "incomplete", ...missing] : ["all"];
              return { id: a.id, name: a.display_name, filters };
            }),
          items: [...mail.values()].filter((item) => item.author === actor.id).reverse(),
        };
      const old = mail.get(p.id);
      if (
        (old?.revision ?? 0) !== p.revision ||
        (old && (old.author !== actor.id || !["draft", "scheduled"].includes(old.state))) ||
        (p.op === "cancel" && old?.state !== "scheduled")
      )
        throw new AdminError(409, "revision_conflict");
      if (p.op !== "cancel" && !p.audience_filter && old?.audience_filter && old.audience_filter !== "all")
        throw new AdminError(400, "invalid_mail_filter");
      if (p.op === "schedule" && p.audience_filter && p.audience_filter !== "all") {
        const { audience } = await this.councilMail(token, { op: "list" });
        if (!audience.some((a) => a.filters.includes(p.audience_filter) && !p.excluded.includes(a.id)))
          throw new AdminError(409, "mail_no_recipients");
      }
      mail.set(p.id, {
        ...(p.op === "cancel" ? old : { ...p, audience_filter: p.audience_filter || "all" }),
        author: actor.id,
        revision: p.revision + 1,
        state: { schedule: "scheduled", cancel: "cancelled", draft: "draft", test: "simulated" }[
          p.op
        ],
        test: p.op === "test",
      });
      return { ok: true };
    },
    async signOut(token) {
      sessions.delete(token);
    },
    async applications(token, { search, type, state, offset }) {
      await this.authorize(token);
      const filtered = applications.filter(
        (row) =>
          row.display_name.toLowerCase().includes(search.toLowerCase()) &&
          (!type || type === row.applicant_type) &&
          (!state || state === row.review_state),
      );
      return {
        applications: filtered
          .slice(offset, offset + 25)
          .map(
            ({ email, original_answers, answers_schema_version, ...summary }) =>
              summary,
          ),
        total: filtered.length,
        offset,
      };
    },
    async application(token, id) {
      await this.authorize(token);
      const application = applications.find((row) => row.id === id);
      if (!application) throw new AdminError(404, "application_not_found");
      return structuredClone({
        application,
        matches: membership.profileMatches(application),
        profile:
          members.find((row) => row.id === application.member_id) || null,
        history: [
          {
            id: randomUUID(),
            event_type: "demo_capture",
            reviewed_revision: 1,
            created_at: application.submitted_at,
            note: "Synthetic application loaded for this local preview. No approval has been recorded.",
          },
          ...membership.membershipReviewHistory(id),
        ],
      });
    },
    async notifications(token, applicationId) {
      await this.authorize(token);
      if (!applications.some((row) => row.id === applicationId))
        throw new AdminError(404, "application_not_found");
      return {
        notifications: notifications
          .filter((job) => job.application_id === applicationId)
          .map(({ application_id, ...job }) => ({
            ...structuredClone(job),
            last_attempt_at: job.updated_at,
            retry_block: retryBlock(job),
          })),
      };
    },
    async retryNotification(token, body) {
      await this.authorize(token);
      const job = notifications.find(
        (row) =>
          row.id === body.job_id && row.application_id === body.application_id,
      );
      if (!job) throw new AdminError(404, "notification_not_found");
      if (job.attempts !== body.attempts)
        throw new AdminError(409, "notification_changed");
      const blocked = retryBlock(job);
      if (blocked) throw new AdminError(409, blocked);
      job.attempts++;
      job.status = retryFailure ? "failed" : "sent";
      job.provider_message_id = retryFailure ? null : randomUUID();
      if (!retryFailure && job.channel === "receipt") {
        job.delivery_outcome = "delivered";
        job.delivery_occurred_at = new Date(now()).toISOString();
      }
      job.failure_code = retryFailure ? "resend_unavailable" : null;
      job.updated_at = new Date(now()).toISOString();
      return this.notifications(token, body.application_id);
    },
    async publicList(resource) {
      if (resource === "seeds")
        return seeds
          .filter((r) => r.publication_state === "published")
          .map(({ id, text, author, tags }) =>
            structuredClone({ id, text, author, tags }),
          );
      if (resource === "members")
        return members
          .filter((r) => r.publication_state === "published")
          .map((r) => ({
            id: r.id,
            name: r.name,
            type:
              r.member_type === "organization" ? "Organization" : "Individual",
            status: "Active",
            location: r.location,
            focusAreas: r.focus_areas,
            contributionAreas: r.contribution_areas,
            vision: r.vision || "",
            website: r.website || "",
            avatar: "",
            dateApplied: "",
            affiliationIds: relationships.affiliations
              .filter(
                (a) =>
                  a.member_id === r.id &&
                  members.some(
                    (m) =>
                      m.id === a.organization_id &&
                      m.publication_state === "published",
                  ),
              )
              .map((a) => a.organization_id),
          }));
      return relationships.contributions
        .filter((r) => r.publication_state === "published")
        .map((r) => ({
          id: r.id,
          title: r.title,
          type: r.contribution_type || "",
          stage: r.stage || "",
          status: "Active",
          description: r.description,
          capitalForm: r.capital_forms,
          links: r.links || [],
          tier: r.tier || "",
          terms: r.terms || "",
          license: r.license || "",
          tags: r.tags,
          dateContributed: r.contributed_at || "",
          contributors: relationships.contributionMembers
            .filter((a) => a.contribution_id === r.id)
            .map((a) =>
              members.find(
                (m) =>
                  m.id === a.member_id && m.publication_state === "published",
              ),
            )
            .filter(Boolean)
            .map((m) => ({ id: m.id, name: m.name })),
        }));
    },
    async messages(token, { offset = 0 } = {}) {
      await this.authorize(token);
      const items = [...contactMessages].sort(
        (a, b) =>
          b.submitted_at.localeCompare(a.submitted_at) ||
          a.id.localeCompare(b.id),
      );
      return structuredClone({
        items: items
          .slice(offset, offset + 25)
          .map(({ email, message, ...summary }) => summary),
        total: items.length,
      });
    },
    async message(token, id) {
      await this.authorize(token);
      const message = contactMessages.find((item) => item.id === id);
      if (!message) throw new AdminError(404, "message_not_found");
      return { message: structuredClone(message) };
    },
    async submit(kind, requestId, payload, ip) {
      const prior = requests.get(requestId);
      if (prior) {
        if (
          prior.kind !== kind ||
          JSON.stringify(prior.payload) !== JSON.stringify(payload)
        )
          throw new AdminError(409, "request_conflict");
        return { ok: true, id: prior.id };
      }
      const key = kind + ip + Math.floor(now() / 3600000),
        total = quotas.get(key) || 0;
      if (total >= (kind === "seed" ? 6 : 3))
        throw new AdminError(429, "rate_limited");
      quotas.set(key, total + 1);
      const id = randomUUID();
      if (kind === "seed")
        seeds.push({
          id,
          ...payload,
          tags: [],
          publication_state: "published",
          revision: 1,
          created_at: new Date(now()).toISOString(),
        });
      else if (kind === "contact") {
        contactMessages.push({
          id,
          ...payload,
          submitted_at: new Date(now()).toISOString(),
          notification_state: "pending",
        });
      } else if (kind === "feedback") {
        // Private fixture persistence is represented by the retained request payload.
      } else
        applications.push({
          id,
          display_name: payload["full-name"],
          applicant_type: payload["applicant-type"] || "individual",
          email: payload.email,
          submitted_at: new Date(now()).toISOString(),
          review_state: "pending",
          revision: 1,
          answers_schema_version: 1,
          member_id: null,
          original_answers: structuredClone(payload),
        });
      requests.set(requestId, { kind, payload: structuredClone(payload), id });
      return { ok: true, id };
    },
    async content(
      token,
      resource,
      { search = "", state = "", offset = 0 } = {},
    ) {
      await this.authorize(token);
      const filtered = rows(resource)
        .filter(
          (r) =>
            (r.text || r.title).toLowerCase().includes(search.toLowerCase()) &&
            (!state || r.publication_state === state),
        )
        .sort(
          (a, b) =>
            b.created_at.localeCompare(a.created_at) ||
            a.id.localeCompare(b.id),
        );
      return structuredClone({
        items: filtered.slice(offset, offset + 25),
        total: filtered.length,
        offset,
      });
    },
    async contentDetail(token, resource, id) {
      await this.authorize(token);
      const item = rows(resource).find((r) => r.id === id);
      if (!item) throw new AdminError(404, "content_not_found");
      return structuredClone({
        item,
        history: events.filter(
          (e) => e.resource === resource && e.target_id === id,
        ),
        contributor_ids: relationships.contributionMembers
          .filter((r) => r.contribution_id === id)
          .map((r) => r.member_id),
      });
    },
    async moderate(token, body) {
      const actor = await this.authorize(token),
        item = rows(body.resource).find((r) => r.id === body.id);
      if (!item) throw new AdminError(404, "content_not_found");
      if (item.revision !== body.revision)
        throw new AdminError(409, "revision_conflict");
      if (item.publication_state === "draft") throw new AdminError(400, "invalid_moderation");
      if (item.publication_state !== body.state) {
        item.publication_state = body.state;
        item.revision++;
        if (body.resource === "contributions" && body.state === "published") {
          for (const credit of relationships.contributionMembers)
            if (credit.contribution_id === item.id)
              membership.creditContribution(item, credit.member_id, actor.id);
        }
        events.push({
          id: randomUUID(),
          resource: body.resource,
          target_id: item.id,
          actor_id: actor.id,
          actor_label: actor.email,
          action: body.state === "hidden" ? "hidden" : "restored",
          revision: item.revision,
          reason: body.reason,
          created_at: new Date(now()).toISOString(),
        });
      }
      return {
        id: item.id,
        revision: item.revision,
        publication_state: item.publication_state,
      };
    },
    async saveContribution(token, body) {
      const draft = body.action === "save-contribution-draft";
      const actor = await this.authorize(token);
      const command = JSON.stringify({
          id: body.id,
          revision: body.revision,
          action: body.action,
          payload: body.payload,
        }),
        prior = requests.get(body.request_id);
      if (prior) {
        if (prior.actor !== actor.id || prior.command !== command)
          throw new AdminError(409, "request_conflict");
        return prior.result;
      }
      let item = relationships.contributions.find((r) => r.id === body.id);
      if (body.id && !item) throw new AdminError(404, "content_not_found");
      if (item && item.revision !== body.revision)
        throw new AdminError(409, "revision_conflict");
      if (
        body.payload.contributor_ids.some(
          (id) => !members.some((m) => m.id === id),
        )
      )
        throw new AdminError(400, "invalid_contributor");
      if (body.action === "save-contribution" && (item?.draft_payload || item?.publication_state === "draft"))
        throw new AdminError(409, "revision_conflict");
      if (!body.payload.links && (item?.links?.length || item?.draft_payload?.links?.length))
        throw new AdminError(409, "revision_conflict");
      const isNew = !item;
      if (isNew) {
        item = {
          id: randomUUID(),
          publication_state: draft ? "draft" : "published",
          tags: [],capital_forms: [],description: "",
          revision: 0,
          created_at: new Date(now()).toISOString(),
        };
        relationships.contributions.push(item);
      }
      const publishingDraft = item.publication_state === "draft" && !draft;
      if (draft) {
        if (item.publication_state === "draft") item.title = body.payload.title;
        item.draft_payload = structuredClone(body.payload);
        item.revision++;
      } else {
        const { contributor_ids, ...fields } = body.payload;
        item.draft_payload = null;
        Object.assign(item, fields, { revision: item.revision + 1 });
        const previous = new Set(relationships.contributionMembers
          .filter((credit) => credit.contribution_id === item.id)
          .map((credit) => credit.member_id));
        relationships.contributionMembers = relationships.contributionMembers.filter(
          (credit) => credit.contribution_id !== item.id || contributor_ids.includes(credit.member_id),
        );
        for (const id of new Set(contributor_ids)) {
          if (previous.has(id)) continue;
          relationships.contributionMembers.push({ contribution_id: item.id, member_id: id });
          membership.creditContribution(item, id, actor.id);
        }
        if (publishingDraft) {
          item.publication_state = "published";
          for (const id of new Set(contributor_ids)) membership.creditContribution(item,id,actor.id);
        }
      }
      events.push({
        id: randomUUID(),
        resource: "contributions",
        target_id: item.id,
        actor_id: actor.id,
        actor_label: actor.email,
        action: draft ? "draft_saved" : publishingDraft ? "published" : isNew ? "created" : "updated",
        revision: item.revision,
        reason: "",
        created_at: new Date(now()).toISOString(),
      });
      const result = { id: item.id, revision: item.revision };
      requests.set(body.request_id, { actor: actor.id, command, result });
      return result;
    },
    async members(token) {
      await this.authorize(token);
      return structuredClone({ members, ...relationships });
    },
  };
}
