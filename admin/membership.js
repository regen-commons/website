/* Private steward forms. Persistence and authority stay behind /api/admin. */
window.createMembershipSubmission = function () {
  let pending = null;
  return async (makeCommand, send) => {
    pending ||= structuredClone(makeCommand());
    const outcome = await send(pending);
    // A transport/server failure may follow a committed write. Recover that
    // exact command before allowing another payload with its request identity.
    if (
      outcome?.ok ||
      (outcome?.status >= 400 &&
        outcome.status < 500 &&
        outcome.code !== "request_conflict")
    )
      pending = null;
    return { uncertain: pending !== null };
  };
};
window.createMembershipUI = function ({
  node,
  link,
  label,
  date,
  control,
  performWrite,
  loadView,
}) {
  const reviewStates = {
    pending: ["approved", "declined", "changes_requested"],
    changes_requested: ["approved", "declined", "pending"],
    approved: ["pending"],
    declined: ["pending"],
    legacy_active: ["approved", "declined", "changes_requested", "pending"],
  };
  function select(form, key, title, options, value = "") {
    const wrap = node("div", null, "editor-field"),
      field = node("select");
    field.id = key;
    field.name = key;
    const caption = node("label", title);
    caption.htmlFor = key;
    for (const [id, text] of options) {
      const option = node("option", text);
      option.value = id;
      field.append(option);
    }
    field.value = value;
    wrap.append(caption, field);
    form.append(wrap);
    return field;
  }
  function form(title, help) {
    const el = node("form", null, "detail-card membership-form");
    el.method = "post";
    el.action = "/api/admin";
    el.append(node("h2", title), node("p", help, "help"));
    return el;
  }
  function finish(
    el,
    title,
    command,
    done = loadView,
    buttonLabel = () => title,
  ) {
    const reason = control(
      el,
      title.replaceAll(" ", "-").toLowerCase() + "-reason",
      "Reason (required, private)",
      "",
      { required: true, max: 1000, multiline: true },
    );
    reason.rows = 2;
    const button = node("button", buttonLabel()),
      status = node("p");
    button.type = "submit";
    status.setAttribute("role", "status");
    el.append(button, status);
    const requestId = crypto.randomUUID();
    const submit = window.createMembershipSubmission();
    const inputs = [...el.querySelectorAll("input,textarea,select")].map(
      (element) => ({ element, disabled: element.disabled }),
    );
    el.addEventListener("submit", async (event) => {
      event.preventDefault();
      const { uncertain } = await submit(
        () => ({
          ...command(new FormData(el)),
          request_id: requestId,
          reason: reason.value,
        }),
        (body) => performWrite(el, body, done),
      );
      if (!el.isConnected) return;
      inputs.forEach(({ element, disabled }) => {
        element.disabled = uncertain || disabled;
      });
      button.textContent = uncertain ? "Retry previous save" : buttonLabel();
      if (uncertain)
        status.append(
          document.createTextNode(
            " The last save is uncertain. Values are locked; retry the previous save before making another change.",
          ),
        );
    });
    return el;
  }
  function showMatches(container, matches) {
    if (!matches.length) return;
    const panel = node("div", null, "notice match-notice");
    const list = node("ul");
    for (const match of matches) {
      const profile = match.kind === "profile";
      const item = node("li");
      const record = link(
        match.name,
        (profile ? "#members/" : "#applications/") + match.id,
      );
      record.target = "_blank";
      record.rel = "noopener";
      item.append(
        record,
        node("span", (profile ? "Profile" : "Application") + " · Same " + match.reasons.join(", ")),
      );
      list.append(item);
    }
    panel.append(
      node("strong", "Possible duplicates"),
      list,
      node("p", "Open a record in a new tab to compare. A shared detail can belong to different people."),
    );
    container.append(panel);
  }
  function confirmNewProfile(form, profiles) {
    if (!profiles.length) return null;
    const caption = node("label", null, "contributor-option");
    const box = node("input");
    box.type = "checkbox";
    box.required = true;
    caption.append(box, document.createTextNode(
      "I checked the suggested profiles. This applicant needs a separate profile.",
    ));
    form.append(caption);
    return box;
  }
  function reviewedProfiles(box, profiles) {
    return box?.checked ? { reviewed_profile_ids: profiles.map((profile) => profile.id) } : {};
  }
  function applicationControls({ application, profile, matches = [] }, memberData) {
    const profiles = matches.filter((match) => match.kind === "profile");
    const root = node("section", null, "membership-controls");
    const review = form(
      "Application review",
      "Approving, declining or requesting changes sends an email. Delivery of an approval marks the member as welcomed. Reopening sends none. Standing and visibility stay unchanged.",
    );
    review.append(
      node(
        "p",
        "Review state: " + label(application.review_state),
        "state-summary",
      ),
    );
    const options = reviewStates[application.review_state] || [];
    const answers = application.original_answers;
    if (options.includes("approved")) {
      const consent = [answers["agreement-reviewed"], answers["governance-consent"]];
      if (consent.some((answer) => answer !== "yes"))
        review.append(
          node(
            "p",
            consent.includes("questions")
              ? "The applicant has questions about the agreement or protocol. Check their notes before deciding."
              : "This application is missing an agreement or consent answer. Confirm it before approving.",
            "notice",
          ),
        );
    }
    const choice = select(review, "review-decision", "Decision", [
      ["", "Choose a decision"],
      ...options.map((state) => [
        state,
        state === "pending"
          ? "Reopen for review"
          : state === "changes_requested"
            ? "Request changes"
            : label(state),
      ]),
    ]);
    choice.required = true;
    const recipient = node(
      "p",
      "Choose a decision to see the email recipient.",
      "help",
    );
    recipient.setAttribute("aria-live", "polite");
    review.append(recipient);
    const applicantMessage = control(
      review,
      "applicant-message",
      "Message to applicant",
      "",
      { max: 4000, multiline: true },
    );
    applicantMessage.rows = 4;
    const messageField = applicantMessage.closest(".editor-field");
    const messageHelp = node(
      "p",
      "Required when requesting changes. Only this message goes in the email. The reason below stays private.",
      "help",
    );
    messageHelp.id = "applicant-message-help";
    applicantMessage.setAttribute("aria-describedby", messageHelp.id);
    messageField.append(messageHelp);
    messageField.hidden = true;
    const confirmation = confirmNewProfile(review, profiles);
    if (confirmation) {
      confirmation.required = false;
      confirmation.parentElement.hidden = true;
    }
    const buttonLabel = () =>
      choice.value === "pending"
        ? "Reopen for review"
        : choice.value === "approved" && !profile
          ? "Approve, create draft and email"
          : "Record decision and email applicant";
    root.append(
      finish(
        review,
        "Record decision",
        (values) => ({
          action: "review-application",
          id: application.id,
          revision: application.revision,
          state: values.get("review-decision"),
          ...reviewedProfiles(confirmation, profiles),
          ...(values.get("review-decision") !== "pending"
            ? { applicant_message: applicantMessage.value }
            : {}),
        }),
        loadView,
        buttonLabel,
      ),
    );
    choice.addEventListener("change", () => {
      if (confirmation) {
        confirmation.checked = false;
        confirmation.required = choice.value === "approved";
        confirmation.parentElement.hidden = !confirmation.required;
      }
      const sends = choice.value && choice.value !== "pending";
      messageField.hidden = !sends;
      applicantMessage.required = choice.value === "changes_requested";
      messageField.querySelector("label").textContent =
        applicantMessage.required
          ? "Message to applicant (required)"
          : "Message to applicant (optional)";
      recipient.textContent = sends
        ? application.email
          ? `Email to ${application.email}. Check the message before saving.`
          : "This application has no email address. The decision cannot reach the applicant by email."
        : choice.value === "pending"
          ? "Reopening records a private review change. No email is sent."
          : "Choose a decision to see the email recipient.";
      review.querySelector('button[type="submit"]').textContent = buttonLabel();
    });
    const section = node("section", null, "detail-card");
    section.append(node("h2", "Member profile"));
    showMatches(section, matches);
    if (profile) {
      section.append(
        node("p", label(profile.publication_state) + " · " + label(profile.membership_status), "help"),
        link("Manage " + profile.name, "#members/" + profile.id),
      );
    } else {
      section.append(
        node(
          "p",
          application.review_state === "approved"
            ? "This approval has no linked profile. Create a draft from the application or link an existing profile."
            : "Approval creates a private draft using the name, location, website and selected contribution areas. If this person already has a profile, link it before approving.",
          "help",
        ),
        link("Create a draft from this application", "#members/new/" + application.id),
      );
    }
    const optionsPanel = node("details");
    optionsPanel.open = profiles.length > 0;
    optionsPanel.append(node("summary", profile ? "Change or remove link" : "Link an existing profile"));
    const linking = form(
      "Profile link",
      "Link only this applicant’s profile. Linking leaves the decision and visibility unchanged.",
    );
    const member = select(
      linking,
      "linked-profile",
      "Profile",
      [
        ["", "No linked profile"],
        ...memberData.members
          .filter((m) => m.member_type === application.applicant_type)
          .map((m) => {
            const suggested = profiles.some((match) => match.id === m.id);
            const title = [m.name, m.location, suggested ? "Possible match" : ""].filter(Boolean);
            return [m.id, title.join(" · ")];
          }),
      ],
      application.member_id || "",
    );
    optionsPanel.append(
      finish(linking, "Save profile link", () => ({
        action: "link-profile",
        id: application.id,
        revision: application.revision,
        member_id: member.value || null,
      })),
    );
    section.append(optionsPanel);
    root.prepend(section);
    return root;
  }
  const steps = [
    ["welcomed", "Welcomed", "Needs welcome"],
    ["profile_reviewed", "Profile reviewed", "Needs profile review"],
    ["first_contribution", "First contribution made", "Awaiting first contribution"],
  ];
  function onboardingFilter(tools) {
    return select(tools, "onboarding-filter", "Onboarding", [
      ["", "All members"],
      ["incomplete", "Incomplete"],
      ...steps.map(([key, , title]) => [key, title]),
      ["complete", "Complete"],
    ]);
  }
  function matchesOnboarding(member, filter) {
    if (!filter) return true;
    const complete = steps.every(([key]) => member[key + "_at"]);
    if (filter === "complete") return complete;
    if (filter === "incomplete") return !complete;
    return !member[filter + "_at"];
  }
  function onboardingProgress(member) {
    const done = steps.filter(([key]) => member[key + "_at"]).length;
    const summary = node("span", `Onboarding ${done}/${steps.length}`, "onboarding-progress");
    const meter = node("progress");
    meter.max = steps.length;
    meter.value = done;
    meter.setAttribute("aria-hidden", "true");
    summary.append(meter);
    return summary;
  }
  function onboarding(member, onSaved) {
    const el = form(
      "Onboarding",
      "Steps update when the approval email is delivered, the profile is published or a contribution appears in the library. Only the council can see this checklist. Manual corrections stay in place.",
    );
    el.classList.add("onboarding");
    const controls = steps.map(([key, title]) => {
      const caption = node("label");
      const box = node("input");
      box.name = key;
      box.type = "checkbox";
      box.checked = !!member[key + "_at"];
      const recorded = node("span", null, "help");
      caption.append(box, node("span", title), recorded);
      el.append(caption);
      return { key, box, recorded };
    });
    const actions = node("div", null, "onboarding-actions");
    const save = node("button", "Save checklist");
    save.type = "submit";
    const status = node("span", "", "help");
    status.setAttribute("role", "status");
    actions.append(save, status);
    el.append(actions);

    const submit = window.createMembershipSubmission();
    function sync() {
      let dirty = false;
      for (const { key, box, recorded } of controls) {
        const stamp = member[key + "_at"];
        const changed = box.checked !== !!stamp;
        if (changed) dirty = true;
        recorded.textContent = changed ? "Unsaved" : stamp ? "Recorded " + date(stamp) : "";
      }
      save.disabled = !dirty;
    }
    sync();
    el.addEventListener("change", () => {
      status.replaceChildren();
      sync();
    });
    el.addEventListener("submit", async (event) => {
      event.preventDefault();
      if (save.disabled) return;
      el.setAttribute("aria-busy", "true");
      const { uncertain } = await submit(
        () => ({
          action: "set-onboarding",
          request_id: crypto.randomUUID(),
          id: member.id,
          revision: member.revision,
          ...Object.fromEntries(controls.map(({ key, box }) => [key, box.checked])),
        }),
        (body) => performWrite(el, body, (result) => {
          const change = result.event;
          Object.assign(member, change.changes.after, {
            revision: result.revision,
            updated_at: change.created_at,
          });
          status.textContent = "Checklist saved.";
          onSaved(change);
        }),
      );
      el.removeAttribute("aria-busy");
      if (!el.isConnected) return;
      for (const { box } of controls) box.disabled = uncertain;
      save.textContent = uncertain ? "Retry previous save" : "Save checklist";
      if (uncertain) {
        status.append(" We couldn’t confirm this update. Retry to check the same save.");
      } else sync();
    });
    return el;
  }

  function history(events) {
    const root = node("section", null, "detail-card");
    root.append(node("h2", "Profile and membership history"));
    if (!events.length)
      root.append(
        node(
          "p",
          "No changes have been recorded. Existing profiles retain their source visibility; membership standing starts unconfirmed.",
          "help",
        ),
      );
    for (const event of events) {
      root.append(
        node("h3", label(event.event_type)),
        node(
          "p",
          date(event.created_at) +
            " · Revision " +
            event.revision +
            " · " +
            (event.actor_label || "Steward"),
          "help",
        ),
        node("p", event.reason),
      );
      const changes = event.changes;
      if (
        ["membership_changed", "visibility_changed"].includes(event.event_type)
      )
        root.append(
          node(
            "p",
            label(changes.before) + " → " + label(changes.after),
            "state-summary",
          ),
        );
      else if (event.event_type === "onboarding_changed") {
        const list = node("ul");
        for (const [key, title] of steps) {
          const field = key + "_at";
          if (changes.before[field] !== changes.after[field])
            list.append(node("li", title + (changes.after[field] ? " · Checked" : " · Unchecked")));
        }
        root.append(list);
      } else if (changes?.after?.profile) {
        const before = changes.before?.profile || {},
          after = changes.after.profile;
        const list = node("ul");
        const value = (v) => (Array.isArray(v) ? v.join(", ") : v) || "Not set";
        for (const key of [
          "name",
          "location",
          "summary",
          "vision",
          "website",
          "avatar",
          "focus_areas",
          "contribution_areas",
        ])
          if (value(before[key]) !== value(after[key])) {
            list.append(
              node(
                "li",
                label(key) +
                  ": " +
                  value(before[key]) +
                  " → " +
                  value(after[key]),
              ),
            );
          }
        if (
          JSON.stringify(changes.before?.organization_ids || []) !==
          JSON.stringify(changes.after.organization_ids || [])
        )
          list.append(node("li", "Affiliation links changed."));
        root.append(list);
      }
    }
    return root;
  }
  function editor(member, data, source, currentOrganizations) {
    const application = source?.application;
    const defaults = member || source?.draft;
    const el = form(
      member ? "Edit curated profile" : "Create a draft profile",
      member?.publication_state === "published"
        ? "This profile is public. Saving changes updates its public fields immediately. Membership standing stays unchanged."
        : "Only enter information suitable for a public profile. Saving keeps this profile private. Publish it separately when ready.",
    );
    const matches = source?.matches || [];
    const profiles = matches.filter((match) => match.kind === "profile");
    showMatches(el, matches);
    const confirmation = confirmNewProfile(el, profiles);
    const fields = {};
    fields.name = control(
      el,
      "profile-name",
      "Profile name (required)",
      defaults?.name || application?.display_name || "",
      { max: 200, required: true },
    );
    const type = select(
      el,
      "profile-type",
      "Member type",
      [
        ["individual", "Individual"],
        ["organization", "Organization"],
      ],
      member?.member_type || application?.applicant_type || "individual",
    );
    type.disabled = !!member || !!application;
    if (member)
      el.append(
        node(
          "p",
          "Member type stays fixed to preserve existing links.",
          "help",
        ),
      );
    for (const [key, title, max, multiline] of [
      ["location", "Location", 300],
      ["summary", "Curated summary", 2000, true],
      ["vision", "Public vision", 5000, true],
      ["website", "Website URL", 2048],
      ["avatar", "Avatar URL", 2048],
      ["focus_areas", "Focus areas, separated by commas", 1600],
      ["contribution_areas", "Contribution areas, separated by commas", 1600],
    ]) {
      fields[key] = control(
        el,
        "profile-" + key,
        title,
        Array.isArray(defaults?.[key]) ? defaults[key].join(", ") : defaults?.[key],
        { max, multiline },
      );
      if (["website", "avatar"].includes(key)) {
        fields[key].type = "url";
        fields[key].pattern = "https?://.+";
        fields[key].title = "Use a URL starting with http:// or https://";
        fields[key].autocomplete = "off";
        fields[key].spellcheck = false;
      }
    }
    const affiliations = node("fieldset");
    affiliations.append(
      node("legend", "Organization affiliations"),
      node(
        "p",
        "Only links between an individual and an organization are supported.",
        "help",
      ),
    );
    const organizations = new Map(
      data.members
        .filter((m) => m.member_type === "organization")
        .map((m) => [m.id, m]),
    );
    for (const org of currentOrganizations) organizations.set(org.id, org);
    for (const org of organizations.values()) {
      const caption = node("label", null, "contributor-option"),
        checkbox = node("input");
      checkbox.type = "checkbox";
      checkbox.name = "organization_ids";
      checkbox.value = org.id;
      checkbox.checked = currentOrganizations.some(
        (current) => current.id === org.id,
      );
      caption.append(checkbox, document.createTextNode(org.name));
      affiliations.append(caption);
    }
    const syncType = () => {
      affiliations.hidden = type.value !== "individual";
      affiliations.querySelectorAll("input").forEach((input) => {
        input.disabled = type.value !== "individual";
      });
    };
    type.addEventListener("change", syncType);
    syncType();
    el.append(affiliations);
    return finish(
      el,
      member ? "Save profile changes" : "Create draft profile",
      (values) => {
        const payload = { name: fields.name.value, member_type: type.value };
        for (const key of [
          "location",
          "summary",
          "vision",
          "website",
          "avatar",
        ])
          payload[key] = fields[key].value;
        for (const key of ["focus_areas", "contribution_areas"])
          payload[key] = fields[key].value
            .split(",")
            .map((v) => v.trim())
            .filter(Boolean);
        payload.organization_ids = values.getAll("organization_ids");
        return {
          action: "save-profile",
          payload,
          ...reviewedProfiles(confirmation, profiles),
          ...(member ? { id: member.id, revision: member.revision } : {}),
          ...(application
            ? {
                application_id: application.id,
                application_revision: application.revision,
              }
            : {}),
        };
      },
      (result) => {
        if (location.hash === "#members/" + result.id) loadView();
        else location.hash = "members/" + result.id;
      },
    );
  }
  function stateForm(member, kind) {
    const standing = kind === "membership";
    const key = standing ? "membership_status" : "publication_state";
    const choices = standing
      ? ["unconfirmed", "active", "paused", "ended"]
      : ["draft", "published", "hidden"];
    const el = form(
      standing ? "Membership standing" : "Profile visibility",
      standing
        ? "Record standing independently. This does not approve an application or hide a public profile."
        : "Publishing shows this profile on the website and records profile review. Hiding it keeps the review date. Membership standing stays unchanged.",
    );
    el.append(node("p", "Current: " + label(member[key]), "state-summary"));
    const choice = select(
      el,
      kind + "-state",
      standing ? "New membership standing" : "New profile visibility",
      [
        ["", "Choose a new state"],
        ...choices.filter((s) => s !== member[key]).map((s) => [s, label(s)]),
      ],
    );
    choice.required = true;
    return finish(
      el,
      standing ? "Update membership standing" : "Update profile visibility",
      () => ({
        action: standing ? "set-membership-status" : "set-profile-visibility",
        id: member.id,
        revision: member.revision,
        state: choice.value,
      }),
    );
  }
  function renderMember(root, detail, data, source) {
    const application = source?.application;
    const member = detail?.member;
    root.append(
      application
        ? link("Back to application", "#applications/" + application.id)
        : link("Back to members", "#members"),
    );
    let events;
    if (member) {
      events = history(detail.history);
      const revision = node("dd", member.revision);
      const summary = node("dl", null, "member-facts detail-card");
      for (const [title, value] of [
        ["Member type", label(member.member_type)],
        ["Membership standing", label(member.membership_status)],
        ["Profile visibility", label(member.publication_state)],
        ["Revision", revision],
      ]) {
        const fact = node("div");
        fact.append(node("dt", title), value === revision ? revision : node("dd", value));
        summary.append(fact);
      }
      root.append(summary, onboarding(member, (change) => {
        revision.textContent = member.revision;
        detail.history.push(change);
        const updated = history(detail.history);
        events.replaceWith(updated);
        events = updated;
      }));
      const controls = node("div", null, "membership-state-grid");
      controls.append(
        stateForm(member, "membership"),
        stateForm(member, "visibility"),
      );
      root.append(controls);
    } else if (application)
      root.append(
        node(
          "p",
          "Creating a profile for " +
            application.display_name +
            ". Check the prefilled details before saving. Contact details and written answers stay in the application.",
          "help",
        ),
      );
    root.append(editor(member, data, source, detail?.organizations || []));
    if (events) root.append(events);
  }
  return { applicationControls, renderMember, onboarding, onboardingFilter, matchesOnboarding, onboardingProgress };
};
