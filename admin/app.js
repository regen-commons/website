(() => {
  "use strict";
  const $ = (id) => document.getElementById(id);
  const messages = {
    mail_permission_required: "You need council email permission to use Communications.",
    invalid_mail: "Check the subject and message. Choose a future time to schedule an email.",
    invalid_mail_filter: "Reload Communications and check the audience before saving.",
    mail_no_recipients: "No recipients still match. Refresh Communications and review your audience.",
    mail_offline: "The email worker is offline. Save a draft and try again later.",
    invalid_code:
      "That code is invalid or expired. Check the code, or request a new one.",
    invalid_email: "Enter a valid email address.",
    steward_required:
      "This account does not have active steward access. Ask a project administrator to check your access.",
    sign_in_required: "Your session has ended. Sign in again to continue.",
    rate_limited: "Too many attempts. Wait a minute before trying again.",
    admin_not_configured:
      "Steward sign-in is not configured yet. Contact the project administrator.",
    revision_conflict:
      "Someone changed this record. Reload to see the latest revision before trying again.",
    profile_review_required:
      "The possible profile matches have changed. Reload to review them before creating a draft.",
    request_conflict:
      "This request was already saved with different content. Reload the record before making another change.",
    invalid_membership_command:
      "Check the private reason, applicant message, selected state, and profile fields.",
    onboarding_unchanged: "No checklist changes to save.",
    invalid_applicant_message:
      "Add a message when requesting changes. Applicant messages must be 4,000 characters or fewer.",
    decision_superseded:
      "A newer review decision replaced this email. It cannot be sent again.",
    invalid_profile:
      "Check the profile fields. URLs must start with http:// or https://.",
    invalid_affiliation:
      "Affiliations must link an individual to an existing organization.",
    profile_type_immutable:
      "Member type cannot change after a profile is created.",
    profile_type_mismatch: "The profile type must match the applicant type.",
    invalid_review_transition:
      "Reopen a completed decision before recording a different outcome.",
    member_not_found: "This member profile could not be found.",
    invalid_contribution: "Check the title and field lengths, then try again.",
    content_not_found: "This content could not be found.",
    application_not_found: "This application could not be found.",
    notification_not_found:
      "This email record could not be found. Refresh its status.",
    notification_changed:
      "Another attempt has already started. Refresh the status before retrying.",
    already_sent:
      "Resend has already accepted this email. It will not be sent again.",
    notification_busy:
      "An email attempt is already in progress. Refresh its status shortly.",
    retry_window_expired:
      "The safe retry window has ended. Check Resend before arranging another email.",
    retry_limit_reached:
      "This email has reached its three-attempt limit. Check the failure reason and Resend.",
    manual_review_required:
      "This email needs manual review in Resend before another send.",
    email_retry_not_configured:
      "Email retries are not configured. Ask an administrator to check the sending service.",
  };
  let signedIn = false,
    loginEmail = "",
    offset = 0,
    messageOffset = 0,
    generation = 0,
    filterTimer = null;
  const filters = { search: "", state: "", type: "" };
  const menuButton = $("workspace-menu-toggle");
  const navigation = $("workspace-navigation");
  const mobileNavigation = window.matchMedia("(max-width: 850px)");
  const nativePopover = "popover" in HTMLElement.prototype;
  function menuIsOpen() {
    return nativePopover && navigation.hasAttribute("popover")
      ? navigation.matches(":popover-open")
      : navigation.hasAttribute("data-menu-open");
  }
  function focusCurrentDestination() {
    (
      navigation.querySelector('[aria-current="page"]') ||
      navigation.querySelector("nav a")
    ).focus();
  }
  function closeMenu() {
    if (!menuIsOpen()) return;
    if (nativePopover) navigation.hidePopover();
    else {
      const hadFocus = navigation.contains(document.activeElement);
      navigation.removeAttribute("data-menu-open");
      navigation.hidden = mobileNavigation.matches;
      if (hadFocus && signedIn) menuButton.focus();
    }
    menuButton.setAttribute("aria-expanded", "false");
  }
  function layoutNavigation() {
    const hadFocus = navigation.contains(document.activeElement);
    closeMenu();
    if (nativePopover) {
      if (mobileNavigation.matches) navigation.setAttribute("popover", "auto");
      else navigation.removeAttribute("popover");
    } else navigation.hidden = mobileNavigation.matches;
    if (hadFocus && signedIn) {
      if (mobileNavigation.matches) menuButton.focus();
      else focusCurrentDestination();
    }
  }
  menuButton.addEventListener("click", (event) => {
    if (!signedIn || !mobileNavigation.matches) {
      event.preventDefault();
      return;
    }
    if (!nativePopover) {
      if (menuIsOpen()) closeMenu();
      else {
        navigation.hidden = false;
        navigation.setAttribute("data-menu-open", "");
        menuButton.setAttribute("aria-expanded", "true");
        focusCurrentDestination();
      }
    }
  });
  navigation.addEventListener("toggle", () => {
    const open = menuIsOpen();
    menuButton.setAttribute("aria-expanded", String(open));
    if (open) focusCurrentDestination();
  });
  $("close-workspace-menu").addEventListener("click", closeMenu);
  navigation.addEventListener("click", (event) => {
    const destination = event.target.closest("nav a");
    if (!destination) return;
    closeMenu();
    if (destination.hash === location.hash) $("view-title").focus();
  });
  document.addEventListener("focusin", (event) => {
    if (
      menuIsOpen() &&
      !navigation.contains(event.target) &&
      event.target !== menuButton
    )
      closeMenu();
  });
  // The fallback retains the same disclosure behavior on browsers without Popover.
  if (!nativePopover) {
    document.addEventListener("pointerdown", (event) => {
      if (
        !navigation.contains(event.target) &&
        !menuButton.contains(event.target)
      )
        closeMenu();
    });
    document.addEventListener("keydown", (event) => {
      if (event.key === "Escape") closeMenu();
    });
  }
  mobileNavigation.addEventListener("change", layoutNavigation);
  layoutNavigation();
  function node(tag, text, className) {
    const element = document.createElement(tag);
    if (text != null) element.textContent = text;
    if (className) element.className = className;
    return element;
  }
  function date(value) {
    if (!value || Number.isNaN(Date.parse(value))) return "Date not recorded";
    return new Intl.DateTimeFormat(undefined, { dateStyle: "medium" }).format(
      new Date(value),
    );
  }
  function label(value) {
    return String(value || "Not recorded")
      .replaceAll("_", " ")
      .replace(/^./, (letter) => letter.toUpperCase());
  }
  function link(text, href) {
    const element = node("a", text);
    element.href = href;
    return element;
  }
  async function api(params, body) {
    const response = await fetch(
      `/api/admin${params ? `?${new URLSearchParams(params)}` : ""}`,
      {
        method: body ? "POST" : "GET",
        credentials: "same-origin",
        cache: "no-store",
        ...(body
          ? {
              headers: { "Content-Type": "application/json" },
              body: JSON.stringify(body),
            }
          : {}),
        signal: AbortSignal.timeout(
          ["retry-email", "review-application"].includes(body?.action) ? 45000 : 15000,
        ),
      },
    );
    const data = await response.json();
    if (!response.ok)
      throw Object.assign(
        new Error(
          messages[data.error] ||
            "We couldn’t load this from the steward service. Please try again.",
        ),
        { code: data.error, status: response.status },
      );
    return data;
  }
  function clearPrivateData() {
    generation++;
    $("member-list").querySelector("dialog[open]")?.close();
    for (const id of [
      "application-list",
      "member-list",
      "detail",
      "queue-count",
      "load-message",
      "content-management",
      "messages",
      "communications",
    ])
      $(id).replaceChildren();
    $("retry").hidden = true;
  }
  function showLogin(message = "") {
    clearTimeout(filterTimer);
    signedIn = false;
    messageOffset = 0;
    closeMenu();
    menuButton.hidden = true;
    clearPrivateData();
    $("signed-in").textContent = "";
    $("view-title").textContent = "Membership requests";
    $("view-description").textContent = "";
    for (const key of Object.keys(filters)) {
      filters[key] = "";
      $(key).value = "";
    }
    offset = 0;
    $("workspace").hidden = true;
    $("login").hidden = false;
    $("email-form").hidden = false;
    $("code-form").hidden = true;
    $("code").value = "";
    $("login-message").textContent = message;
    $("retry-sign-out").hidden = true;
  }
  function showWorkspace(user) {
    signedIn = true;
    menuButton.hidden = false;
    $("login").hidden = true;
    $("workspace").hidden = false;
    $("signed-in").textContent = user.email;
    $("code").value = "";
    $("login-message").textContent = "";
    loadView();
  }
  async function submit(action) {
    const current = ++generation;
    const buttons = [...$("login").querySelectorAll("button")];
    buttons.forEach((button) => {
      button.disabled = true;
    });
    $("login-message").textContent =
      action === "request-code"
        ? "Requesting a code…"
        : "Checking your code and steward access…";
    try {
      if (action === "request-code") loginEmail = $("email").value.trim();
      const data = await api(null, {
        action,
        email: loginEmail,
        ...(action === "verify-code" ? { code: $("code").value.trim() } : {}),
      });
      if (current !== generation) return;
      if (action === "request-code") {
        $("email-form").hidden = true;
        $("code-form").hidden = false;
        $("login-message").textContent = "";
        $("code").focus();
      } else showWorkspace(data.user);
    } catch (error) {
      if (current !== generation) return;
      $("login-message").textContent = error.status
        ? error.message
        : "The connection failed. Please try again.";
      if (error.status === 403) {
        showLogin(messages.steward_required);
        $("email").focus();
      }
    } finally {
      buttons.forEach((button) => {
        button.disabled = false;
      });
    }
  }
  $("email-form").addEventListener("submit", (event) => {
    event.preventDefault();
    submit("request-code");
  });
  $("code-form").addEventListener("submit", (event) => {
    event.preventDefault();
    submit("verify-code");
  });
  $("change-email").addEventListener("click", () => {
    showLogin();
    $("email").focus();
  });
  async function signOut() {
    showLogin("Signing out…");
    $("email-form").hidden = true;
    try {
      await api(null, { action: "sign-out" });
      $("login-message").textContent = "You’re signed out.";
    } catch {
      $("login-message").textContent =
        "Private data has been cleared from this page, but sign-out could not be confirmed. Retry when your connection returns.";
      $("retry-sign-out").hidden = false;
    }
    $("email-form").hidden = false;
    ($("retry-sign-out").hidden ? $("email") : $("retry-sign-out")).focus();
  }
  $("sign-out").addEventListener("click", signOut);
  $("retry-sign-out").addEventListener("click", signOut);
  function profileCard(profile, checklist) {
    const card = node("article", null, "profile-card");
    card.append(
      node("span", label(profile.publication_state), "badge"),
      node("h2", profile.name),
      node(
        "p",
        `${label(profile.member_type)} · ${profile.location || "Location not set"}`,
        "muted",
      ),
    );
    if (checklist) card.append(checklist);
    card.append(
      node(
        "p",
        profile.summary || "No public summary has been curated.",
        "profile-summary",
      ),
    );
    if (profile.vision) card.append(node("h3", "Vision"), node("p", profile.vision));
    const tags = node("div");
    for (const tag of [...profile.focus_areas, ...profile.contribution_areas])
      tags.append(node("span", tag, "tag"));
    card.append(tags);
    if (profile.website) {
      try {
        const url = new URL(profile.website);
        if (["https:", "http:"].includes(url.protocol)) {
          const website = link("Visit website (new tab)", url.href);
          website.target = "_blank";
          website.rel = "noreferrer noopener";
          const paragraph = node("p");
          paragraph.append(website);
          card.append(paragraph);
        }
      } catch {
        /* Invalid imported URLs are not made clickable. */
      }
    }
    return card;
  }
  function renderQueue(data) {
    $("queue-count").textContent =
      `${data.total} ${data.total === 1 ? "membership request" : "membership requests"}${data.total ? ` · ${offset + 1}–${offset + data.applications.length}` : ""}`;
    for (const application of data.applications) {
      if (
        ![...$("state").options].some(
          (option) => option.value === application.review_state,
        )
      ) {
        const option = node("option", label(application.review_state));
        option.value = application.review_state;
        $("state").append(option);
      }
      const row = node("article", null, "application-row"),
        identity = node("div"),
        meta = node("div", null, "meta");
      identity.append(
        link(application.display_name, `#applications/${application.id}`),
        node(
          "p",
          `${label(application.applicant_type)}${application.cohort ? ` · ${application.cohort}` : ""}`,
        ),
      );
      meta.append(
        node("span", date(application.submitted_at)),
        node(
          "p",
          application.nominator ? `Nominated by ${application.nominator}` : "",
        ),
      );
      if (application.review_state === "approved") {
        identity.append(
          application.member_id
            ? link("Manage profile", "#members/" + application.member_id)
            : link("Create missing draft", "#members/new/" + application.id),
        );
      }
      row.append(
        identity,
        node("span", label(application.review_state), "badge"),
        meta,
      );
      $("application-list").append(row);
    }
    if (!data.applications.length)
      $("application-list").append(
        node(
          "p",
          "No membership requests match these filters. Try a different name or select all types and states.",
          "empty",
        ),
      );
    $("pagination").hidden = data.total <= 25;
    $("previous").disabled = offset === 0;
    $("next").disabled = offset + data.applications.length >= data.total;
  }
  const answerLabels = {
    "preferred-contact": "Other contact method",
    telegram: "Telegram",
    "contribution-area-other": "Other contribution area",
    "regen-relationship": "Relationship to regenerative work",
    "values-resonance": "Alignment with core values",
    "meaningful-participation": "Meaningful participation",
    "capital-contribution": "Pathways to contribution",
    "org-rep": "Organization representative",
    "org-description": "Organization mission and activities",
    "governance-consent": "Governance consent",
    "closing-notes": "Closing notes",
    "other-colleagues": "Colleague contact details",
    "agreement-reviewed": "Membership agreement",
    "contribution-area": "Contribution areas",
    values: "Values that matter most",
    participation: "How they'd like to take part",
    constraints: "Availability and access needs",
  };
  function emailDeliveryCard(application) {
    const card = node("section", null, "detail-card email-delivery"),
      heading = node("h2", "Email delivery"),
      content = node("div"),
      status = node("p", "", "help"),
      refresh = node("button", "Refresh email status", "text-button");
    heading.tabIndex = -1;
    status.setAttribute("role", "status");
    refresh.type = "button";
    card.append(
      heading,
      node(
        "p",
        "Delivered means the recipient’s mail server accepted the email. It does not confirm inbox placement.",
        "help",
      ),
      content,
      status,
      refresh,
    );
    const states = {
      pending: "Pending",
      sending: "Sending",
      sent: "Accepted by Resend",
      failed: "Failed",
      skipped: "Not sent",
      needs_review: "Needs review",
      superseded: "Superseded",
    };
    const reasons = {
      resend_not_configured: "Email sending is not configured.",
      recipients_not_configured:
        "No steward notification recipients are configured.",
      resend_authentication_failed:
        "Resend denied this send. Ask an administrator to check the sending key and sender domain.",
      resend_rate_limited:
        "Resend temporarily limited sending. Wait before retrying.",
      resend_idempotency_conflict:
        "Resend found different email content for this send identity. Check Resend before sending again.",
      resend_invalid_request:
        "Resend rejected the email details. Check the sender and recipient configuration.",
      resend_unavailable: "Resend was temporarily unavailable.",
      resend_rejected: "Resend rejected the send request.",
      resend_invalid_response:
        "Resend did not return a usable message ID. The outcome is uncertain; check Resend.",
      notification_timeout:
        "The send timed out before its outcome was confirmed.",
      notification_connection_failed:
        "The connection failed before the send outcome was confirmed.",
    };
    const blocks = {
      decision_superseded:
        "A newer review decision replaced this email. No further attempt will be made.",
      already_sent: "Accepted emails cannot be retried here.",
      retry_window_expired:
        "Retry closed: the safe sending window has ended. Check Resend manually.",
      retry_limit_reached:
        "Retry closed: three attempts have been made. Check Resend manually.",
      notification_busy:
        "An attempt is in progress. Refresh the status shortly.",
      manual_review_required:
        "Check Resend manually before arranging another email.",
    };
    let busy = false;
    async function update(body) {
      if (busy) return;
      busy = true;
      const current = generation;
      card.setAttribute("aria-busy", "true");
      const buttons = [...card.querySelectorAll("button")];
      buttons.forEach((button) => (button.disabled = true));
      status.textContent = body ? "Retrying email…" : "Checking email status…";
      try {
        const data = await api(
          body ? null : { resource: "email-deliveries", id: application.id },
          body,
        );
        if (current !== generation || !signedIn) return;
        content.replaceChildren();
        if (!data.notifications.length)
          content.append(
            node(
              "p",
              "No email delivery recorded. Imported requests are not emailed automatically.",
              "muted",
            ),
          );
        for (const job of data.notifications) {
          const entry = node("article", null, "email-job"),
            title =
              job.channel === "receipt"
                ? "Membership receipt"
                : job.channel === "decision"
                  ? `${label(job.decision_state)} email · Revision ${job.decision_revision}`
                  : "Steward notification",
            list = node("dl");
          const delivery =
            job.delivery_outcome === "delivered"
              ? "Delivered"
              : job.delivery_outcome === "bounced"
                ? "Bounced"
                : null;
          entry.append(
            node("h3", title),
            node("span", delivery || states[job.status] || "Unknown", "badge"),
          );
          if (job.delivery_outcome === "bounced")
            entry.append(
              node(
                "p",
                "Check the recipient address and view the bounce details in Resend before arranging another email.",
                "help",
              ),
            );
          if (delivery && job.delivery_occurred_at)
            list.append(
              node(
                "dt",
                job.delivery_outcome === "bounced"
                  ? "Bounced at"
                  : "Delivered at",
              ),
              node(
                "dd",
                new Intl.DateTimeFormat(undefined, {
                  dateStyle: "medium",
                  timeStyle: "short",
                }).format(new Date(job.delivery_occurred_at)),
              ),
            );
          if (
            job.status === "sent" &&
            !delivery &&
            ["receipt", "decision"].includes(job.channel)
          )
            entry.append(node("p", "No delivery or bounce reported.", "help"));
          if (["receipt", "decision"].includes(job.channel))
            entry.append(
              node(
                "p",
                job.recipient || application.email,
                "help email-recipient",
              ),
            );
          if (job.applicant_message)
            entry.append(
              node("p", "Message to applicant", "help"),
              node("p", job.applicant_message, "applicant-message"),
            );
          list.append(
            node("dt", "Attempts"),
            node("dd", `${job.attempts} of 3`),
          );
          if (job.attempts)
            list.append(
              node("dt", "Last attempt"),
              node(
                "dd",
                job.last_attempt_at
                  ? new Intl.DateTimeFormat(undefined, {
                      dateStyle: "medium",
                      timeStyle: "short",
                    }).format(new Date(job.last_attempt_at))
                  : "Not recorded",
              ),
            );
          const messageId = node("dd");
          if (job.provider_message_id) {
            messageId.append(node("code", job.provider_message_id));
            const open = link(
              "View in Resend ↗",
              `https://resend.com/emails/${encodeURIComponent(job.provider_message_id)}`,
            );
            open.target = "_blank";
            open.rel = "noreferrer noopener";
            messageId.append(node("br"), open);
          } else messageId.textContent = "Not recorded";
          list.append(node("dt", "Resend message ID"), messageId);
          if (
            job.failure_code ||
            ["failed", "needs_review"].includes(job.status)
          )
            list.append(
              node("dt", "Last failure reason"),
              node(
                "dd",
                reasons[job.failure_code] ||
                  "No failure reason was recorded for this earlier attempt.",
              ),
            );
          entry.append(list);
          if (job.retry_block == null) {
            const retry = node(
              "button",
              job.channel === "receipt"
                ? "Retry receipt email"
                : job.channel === "decision"
                  ? job.attempts
                    ? "Retry decision email"
                    : "Send decision email"
                  : "Retry steward email",
              "secondary",
            );
            retry.type = "button";
            retry.addEventListener("click", () =>
              update({
                action: "retry-email",
                application_id: application.id,
                job_id: job.id,
                attempts: job.attempts,
              }),
            );
            entry.append(retry);
          } else
            entry.append(
              node(
                "p",
                blocks[job.retry_block] || "Retry is unavailable.",
                "help",
              ),
            );
          content.append(entry);
        }
        status.textContent = body
          ? "Email attempt recorded. Check the updated status above."
          : "Email status is up to date.";
        if (body) heading.focus();
      } catch (error) {
        if (current !== generation || !signedIn) return;
        if ([401, 403].includes(error.status) && error.code !== "mail_permission_required") {
          showLogin(error.message);
          $("email").focus();
          return;
        }
        status.textContent =
          body && (!error.status || error.status >= 500)
            ? "We couldn’t confirm this email attempt. Refresh email status before retrying."
            : error.status
              ? error.message
              : "The connection failed. Refresh email status to check the outcome before retrying.";
      } finally {
        busy = false;
        card.removeAttribute("aria-busy");
        buttons.forEach((button) => (button.disabled = false));
      }
    }
    refresh.addEventListener("click", () => update());
    update();
    return card;
  }
  function renderDetail({ application, profile, history, matches }, memberData) {
    $("view-title").textContent = application.display_name;
    $("view-description").textContent =
      `${label(application.review_state)} · ${label(application.applicant_type)} · ${date(application.submitted_at)} · Revision ${application.revision}`;
    const shortcut = node("button", "Profile and decision", "text-button review-shortcut");
    shortcut.type = "button";
    $("detail").append(link("Back to membership requests", "#applications"), shortcut);
    const grid = node("div", null, "detail-grid application-grid"),
      privateColumn = node("div", null, "application-answers"),
      publicColumn = node("div", null, "application-profile");
    const answers = node("section", null, "detail-card");
    answers.append(
      node("p", "Private · stewards only", "eyebrow"),
      node("h2", "Original application"),
    );
    const list = node("dl");
    list.append(node("dt", "Email"), node("dd", application.email || "Not provided"));
    for (const [key, value] of Object.entries(application.original_answers)) {
      if (key === "email" && value === application.email) continue;
      if (key === "full-name" && value === application.display_name) continue;
      if (key === "applicant-type" && value === application.applicant_type) continue;
      if (value === null || value === "" || (Array.isArray(value) && !value.length)) continue;
      const title = Object.hasOwn(answerLabels, key) ? answerLabels[key] : label(key.replaceAll("-", " "));
      const answer = Array.isArray(value)
        ? value.map((v) => key === "contribution-area" ? label(String(v).replaceAll("-", " ")) : v).join(", ")
        : typeof value === "object" ? JSON.stringify(value, null, 2) : String(value);
      list.append(node("dt", title), node("dd", answer));
    }
    answers.append(
      list,
      node(
        "p",
        `Original answers · schema version ${application.answers_schema_version}`,
        "help",
      ),
    );
    const events = node("details", null, "detail-card");
    events.append(node("summary", "Record history (" + history.length + ")"));
    if (!history.length)
      events.append(node("p", "No review events have been recorded.", "muted"));
    for (const event of history)
      events.append(
        node("h3", label(event.event_type)),
        node(
          "p",
          `${date(event.created_at)} · Reviewed revision ${event.reviewed_revision}${event.actor_label ? " · " + event.actor_label : ""}${event.to_state && event.event_type !== "profile_linked" ? " · " + label(event.from_state) + " → " + label(event.to_state) : ""}`,
          "help",
        ),
        node("p", event.note),
        ...(event.applicant_message
          ? [
              node("p", "Message to applicant", "help"),
              node("p", event.applicant_message, "applicant-message"),
            ]
          : []),
        ...(["approved", "profile_linked"].includes(event.event_type) && event.changes
          ? [
              node(
                "p",
                "Profile link: " +
                  (memberData.members.find((m) => m.id === event.changes.before)
                    ?.name || "None") +
                  " → " +
                  (memberData.members.find((m) => m.id === event.changes.after)
                    ?.name || "None"),
                "help",
              ),
            ]
          : []),
      );
    privateColumn.append(answers, events);
    const controls = membershipUI.applicationControls({ application, profile, matches }, memberData);
    controls.tabIndex = -1;
    shortcut.addEventListener("click", () => {
      controls.focus({ preventScroll: true });
      controls.scrollIntoView({ block: "start" });
    });
    publicColumn.append(controls);
    if (profile) {
      const preview = node("details", null, "detail-card");
      preview.append(node("summary", "Profile preview"), profileCard(profile));
      publicColumn.append(preview);
    }
    publicColumn.append(emailDeliveryCard(application));
    grid.append(privateColumn, publicColumn);
    $("detail").append(grid);
  }
  function renderMembers(data) {
    const root = $("member-list");
    const tools = node("div", null, "filters");
    const search = control(tools, "member-search", "Search members", "");
    search.autocomplete = "off";
    search.type = "search";
    search.placeholder = "Name or location";
    search.closest(".editor-field").classList.add("search-field");
    const onboarding = membershipUI.onboardingFilter(tools);
    const caption = node("div", null, "directory-caption");
    const count = node("span", null, "muted");
    count.setAttribute("role", "status");
    const list = node("div");
    const dialog = node("dialog", null, "member-dialog");
    dialog.setAttribute("aria-labelledby", "member-dialog-name");
    let changedMember = null;
    const saving = () => dialog.querySelector('.onboarding[aria-busy="true"]');
    dialog.addEventListener("cancel", (event) => {
      if (saving()) event.preventDefault();
    });
    dialog.addEventListener("close", () => {
      if (dialog.open || !dialog.isConnected) return;
      dialog.replaceChildren();
      if (changedMember) {
        filterMembers(changedMember);
        changedMember = null;
      }
    });
    caption.append(count, link("Create a draft profile", "#members/new"));
    root.append(tools, caption, list, dialog);

    function showMember(member) {
      const actions = node("div", null, "dialog-actions");
      const close = node("button", "Close", "secondary");
      close.type = "button";
      close.autofocus = true;
      close.addEventListener("click", () => {
        if (!saving()) dialog.close();
      });
      const manage = link("Manage profile", "#members/" + member.id);
      manage.addEventListener("click", (event) => {
        if (saving()) event.preventDefault();
      });
      actions.append(manage, close);
      const card = profileCard(member, membershipUI.onboarding(member, () => {
        changedMember = member;
      }));
      card.querySelector("h2").id = "member-dialog-name";
      card.querySelector(".badge").before(
        node("span", label(member.membership_status), "badge"),
      );
      const affiliations = data.affiliations
        .filter((item) => item.member_id === member.id)
        .map(
          (item) =>
            data.members.find((row) => row.id === item.organization_id)?.name,
        )
        .filter(Boolean);
      const contributions = data.contributionMembers
        .filter((item) => item.member_id === member.id)
        .map((item) =>
          data.contributions.find((row) => row.id === item.contribution_id),
        )
        .filter(Boolean);
      card.append(
        node("h3", "Affiliations"),
        node("p", affiliations.join(", ") || "None recorded", "muted"),
        node("h3", "Contributions"),
      );
      if (!contributions.length)
        card.append(node("p", "None recorded", "muted"));
      for (const contribution of contributions)
        card.append(
          node(
            "p",
            `${contribution.title} · ${label(contribution.publication_state)}`,
          ),
        );
      dialog.replaceChildren(actions, card);
      dialog.showModal();
    }

    const members = data.members.slice().sort((a, b) => a.name.localeCompare(b.name));
    function filterMembers(restoreFocus) {
      const query = search.value.trim().toLowerCase();
      const matches = members.filter((member) =>
        membershipUI.matchesOnboarding(member, onboarding.value) &&
        [member.name, member.location].some((value) => (value || "").toLowerCase().includes(query)),
      );
      list.replaceChildren();
      count.textContent = query || onboarding.value
        ? `${matches.length} of ${members.length} profiles`
        : `${members.length} member ${members.length === 1 ? "profile" : "profiles"}`;
      if (!matches.length)
        list.append(node("p", members.length ? "No matching members. Try another search or onboarding filter." : "No member profiles yet.", "empty"));
      let focusTarget = onboarding;
      for (const member of matches) {
        const row = node("button", null, "member-row");
        if (member === restoreFocus) focusTarget = row;
        row.type = "button";
        row.setAttribute("aria-haspopup", "dialog");
        const identity = node("span", null, "member-identity");
        identity.append(
          node("strong", member.name),
          node("span", [label(member.member_type), member.location].filter(Boolean).join(" · "), "muted"),
        );
        const states = node("span", null, "member-states");
        states.append(
          node("span", label(member.membership_status), "badge"),
          node("span", label(member.publication_state), "badge"),
        );
        row.append(identity, membershipUI.onboardingProgress(member), states, node("span", "View details", "member-open"));
        row.addEventListener("click", () => showMember(member));
        list.append(row);
      }
      if (restoreFocus) focusTarget.focus({ preventScroll: focusTarget !== onboarding });
    }
    search.addEventListener("input", () => filterMembers());
    onboarding.addEventListener("change", () => filterMembers());
    filterMembers();
  }
  const contentFilters = {
    seeds: { search: "", state: "", offset: 0 },
    contributions: { search: "", state: "", offset: 0 },
  };
  function control(form, key, title, value, options = {}) {
    const wrap = node("div", null, "editor-field"),
      id = "edit-" + key;
    const labelElement = node("label", title);
    labelElement.htmlFor = id;
    const input = document.createElement(
      options.multiline ? "textarea" : "input",
    );
    input.id = id;
    input.name = key;
    input.value = value || "";
    if (options.max) input.maxLength = options.max;
    if (options.required) input.required = true;
    if (options.multiline) input.rows = 4;
    wrap.append(labelElement, input);
    form.append(wrap);
    return input;
  }
  async function performWrite(form, body, done) {
    const current = generation,
      controls = [...form.querySelectorAll("button,input,textarea,select")].map(
        (element) => ({ element, disabled: element.disabled }),
      );
    const status = form.querySelector('[role="status"]');
    controls.forEach(({ element }) => (element.disabled = true));
    status.textContent = "Saving…";
    try {
      const result = await api(null, body);
      if (current !== generation || !signedIn) return;
      done(result);
      return { ok: true };
    } catch (error) {
      if (current !== generation || !signedIn) return;
      if ([401, 403].includes(error.status) && error.code !== "mail_permission_required") {
        showLogin(error.message);
        $("email").focus();
        return;
      }
      status.textContent = error.status
        ? error.message
        : "We couldn’t confirm this save. Keep this form open and retry, or check the list before creating another entry.";
      if (["revision_conflict", "request_conflict", "profile_review_required"].includes(error.code)) {
        const reload = node("button", "Reload latest revision", "secondary");
        reload.type = "button";
        reload.addEventListener("click", loadView);
        status.append(document.createTextNode(" "), reload);
      }
      return { status: error.status, code: error.code };
    } finally {
      controls.forEach(
        ({ element, disabled }) => (element.disabled = disabled),
      );
    }
  }
  function renderContentList(resource, data) {
    const root = $("content-management"),
      filter = contentFilters[resource],
      form = node("form", null, "filters");
    form.setAttribute("role", "search");
    control(form, "content-search", "Search " + resource, filter.search, {
      max: 100,
    });
    const wrap = node("div"),
      caption = node("label", "Publication state"),
      select = node("select");
    caption.htmlFor = "content-state";
    select.id = "content-state";
    for (const [value, title] of [
      ["", "All states"],
      ["published", "Published"],
      ["hidden", "Hidden"],
      ...(resource === "contributions" ? [["draft", "Draft"]] : []),
    ]) {
      const option = node("option", title);
      option.value = value;
      select.append(option);
    }
    select.value = filter.state;
    wrap.append(caption, select);
    form.append(wrap, node("button", "Apply filters", "secondary"));
    form.addEventListener("submit", (e) => {
      e.preventDefault();
      filter.search = form.elements["content-search"].value.trim();
      filter.state = select.value;
      filter.offset = 0;
      loadView();
    });
    root.append(form);
    if (resource === "contributions")
      root.append(link("Add contribution →", "#contributions/new"));
    root.append(
      node(
        "p",
        `${data.total} ${data.total === 1 ? resource.slice(0, -1) : resource} · newest first`,
        "help",
      ),
    );
    if (!data.items.length)
      root.append(node("p", "No content matches these filters.", "empty"));
    for (const item of data.items) {
      const row = node("article", null, "application-row"),
        identity = node("div");
      identity.append(
        link(item.text || item.title, `#${resource}/${item.id}`),
        node("p", (item.tags || []).join(" · "), "help"),
      );
      row.append(
        identity,
        node("span", label(item.publication_state), "badge"),
        node("span", date(item.created_at), "help"),
      );
      root.append(row);
    }
    if (data.total > 25) {
      const pager = node("div", null, "pagination");
      for (const [title, delta] of [
        ["Previous", -25],
        ["Next", 25],
      ]) {
        const button = node("button", title, "secondary");
        button.type = "button";
        button.disabled =
          delta < 0
            ? filter.offset === 0
            : filter.offset + data.items.length >= data.total;
        button.addEventListener("click", () => {
          filter.offset += delta;
          loadView();
        });
        pager.append(button);
      }
      root.append(pager);
    }
  }
  function contributionEditor(item, contributorIds, members) {
    const form = node("form", null, "detail-card contribution-editor");
    form.append(
      node("h2", item ? "Edit contribution" : "Add contribution"),
      node(
        "p",
        item
          ? "Editing keeps the current publication state."
          : "Saving publishes this contribution immediately.",
        "help",
      ),
    );
    for (const [key, title, max, multiline] of [
      ["title", "Title", 200, false],
      ["description", "Description", 10000, true],
      ["contribution_type", "Type", 100, false],
      ["stage", "Stage", 100, false],
      ["tier", "Tier", 100, false],
      ["terms", "Terms", 10000, true],
      ["license", "License", 200, false],
    ])
      control(form, key, title, item?.[key], {
        max,
        multiline,
        required: key === "title",
      });
    control(form, "tags", "Tags separated by commas", item?.tags?.join(", "), {
      max: 1600,
    });
    control(
      form,
      "capital_forms",
      "Capital forms separated by commas",
      item?.capital_forms?.join(", "),
      { max: 1600 },
    );
    const fieldset = node("fieldset");
    fieldset.append(node("legend", "Contributors"));
    fieldset.append(
      node(
        "p",
        "A published entry records each contributor’s first contribution. Only published profiles appear in the public credits.",
        "help",
      ),
    );
    for (const member of members) {
      const labelElement = node("label", null, "contributor-option"),
        checkbox = node("input");
      checkbox.type = "checkbox";
      checkbox.name = "contributor_ids";
      checkbox.value = member.id;
      checkbox.checked = contributorIds.includes(member.id);
      labelElement.append(
        checkbox,
        document.createTextNode(
          `${member.name} · ${label(member.member_type)} · ${label(member.publication_state)}`,
        ),
      );
      fieldset.append(labelElement);
    }
    form.append(fieldset);
    const status = node("p");
    status.setAttribute("role", "status");
    const save = node("button", item ? "Save changes" : "Publish contribution");
    form.append(save, status);
    const requestId = crypto.randomUUID();
    form.addEventListener("submit", (e) => {
      e.preventDefault();
      const values = new FormData(form),
        payload = {};
      for (const key of [
        "title",
        "description",
        "contribution_type",
        "stage",
        "tier",
        "terms",
        "license",
      ])
        payload[key] = values.get(key);
      for (const key of ["tags", "capital_forms"])
        payload[key] = values
          .get(key)
          .split(",")
          .map((v) => v.trim())
          .filter(Boolean);
      payload.contributor_ids = values.getAll("contributor_ids");
      performWrite(
        form,
        {
          action: "save-contribution",
          request_id: requestId,
          ...(item ? { id: item.id, revision: item.revision } : {}),
          payload,
        },
        (result) => {
          if (location.hash === `#contributions/${result.id}`) loadView();
          else location.hash = `contributions/${result.id}`;
        },
      );
    });
    return form;
  }
  function renderContentDetail(resource, data, memberData) {
    const root = $("content-management"),
      item = data?.item;
    root.append(link(`← Back to ${resource}`, `#${resource}`));
    if (item) {
      $("view-title").textContent = resource === "seeds" ? "Seed" : item.title;
      const card = node("article", null, "detail-card");
      card.append(
        node("span", label(item.publication_state), "badge"),
        node("h2", item.text || item.title),
        node(
          "p",
          `Revision ${item.revision} · ${date(item.created_at)}`,
          "help",
        ),
      );
      if (resource === "seeds")
        card.append(
          node("p", item.author || "Anonymous", "muted"),
          node("p", (item.tags || []).join(" · "), "help"),
        );
      const form = node("form", null, "moderation-form");
      control(form, "reason", "Reason for this moderation action", "", {
        required: true,
        max: 1000,
        multiline: true,
      });
      const button = node(
        "button",
        item.publication_state === "hidden"
          ? "Restore publication"
          : "Hide from public site",
        "secondary",
      );
      const status = node("p");
      status.setAttribute("role", "status");
      form.append(button, status);
      form.addEventListener("submit", (e) => {
        e.preventDefault();
        performWrite(
          form,
          {
            action: "moderate",
            resource,
            id: item.id,
            revision: item.revision,
            state: item.publication_state === "hidden" ? "published" : "hidden",
            reason: form.elements.reason.value,
          },
          loadView,
        );
      });
      card.append(form);
      root.append(card);
    }
    if (resource === "contributions")
      root.append(
        contributionEditor(
          item,
          data?.contributor_ids || [],
          memberData.members,
        ),
      );
    if (item) {
      const history = node("section", null, "detail-card");
      history.append(node("h2", "Content history"));
      if (!data.history.length)
        history.append(
          node("p", "No steward actions have been recorded.", "muted"),
        );
      for (const event of data.history)
        history.append(
          node("h3", label(event.action)),
          node(
            "p",
            `${date(event.created_at)} · Revision ${event.revision} · ${event.actor_label || "Steward"}`,
            "help",
          ),
          node("p", event.reason || ""),
        );
      root.append(history);
    }
  }
  const membershipUI = window.createMembershipUI({
    node,
    link,
    label,
    date,
    control,
    performWrite,
    loadView,
  });
  function renderMail({ ready, audience, items }) {
    const root = $("communications");
    const filters = new Map([
      ["all", "All eligible members"],
      ["incomplete", "Any incomplete step"],
      ["welcomed", "Needs welcome"],
      ["profile_reviewed", "Needs profile review"],
      ["first_contribution", "Awaiting first contribution"],
    ]);
    const zone = Intl.DateTimeFormat().resolvedOptions().timeZone;
    const when = (value) =>
      new Date(value).toLocaleString(undefined, {
        dateStyle: "medium",
        timeStyle: "short",
      });
    function button(title, click, primary = false) {
      const b = node("button", title, primary ? "" : "secondary");
      b.type = "button";
      b.addEventListener("click", click);
      return b;
    }
    function compose(item = {}) {
      root.replaceChildren();
      if (!ready) root.append(offline());
      const form = node("form", null, "detail-card");
      const id = item.id || crypto.randomUUID();
      const revision = item.revision || 0;
      const subject = control(form, "subject", "Subject", item.subject, {
        required: true,
        max: 160,
      });
      const body = control(form, "body", "Message (plain text)", item.body, {
        required: true,
        multiline: true,
        max: 6000,
      });
      body.rows = 10;
      const filter = node("select");
      filter.id = "mail-onboarding";
      const caption = node("label", "Onboarding filter");
      caption.htmlFor = filter.id;
      for (const [key, title] of filters) filter.add(new Option(title, key));
      filter.value = item.audience_filter ?? "all";
      filter.required = true;
      form.append(caption, filter, node("p",
        "The audience updates when sending starts. Follow-ups only include members with a linked checklist.",
        "help"));
      const people = node("details");
      const count = node("summary");
      count.setAttribute("aria-live", "polite");
      people.append(
        count,
        node(
          "p",
          "Clear a name to exclude that person, even if you switch filters."
        )
      );
      const excluded = new Set(item.excluded);
      const names = node("div");
      people.append(names);
      let selected = [];
      function recount() {
        selected = audience.filter((a) =>
          (filter.value === "all" || a.filters?.includes(filter.value)) && !excluded.has(a.id)
        );
        count.textContent = selected.length + (selected.length === 1 ? " recipient now" : " recipients now");
      }
      function updateAudience() {
        names.replaceChildren();
        for (const person of audience) {
          if (filter.value !== "all" && !person.filters?.includes(filter.value)) continue;
          const label = node("label");
          const box = node("input");
          box.type = "checkbox";
          box.checked = !excluded.has(person.id);
          box.onchange = () => {
            if (box.checked) excluded.delete(person.id);
            else excluded.add(person.id);
            recount();
          };
          label.append(box, document.createTextNode(" " + person.name));
          names.append(label);
        }
        if (!names.childElementCount) names.append(node("p", "No members match this filter."));
        recount();
      }
      filter.addEventListener("change", updateAudience);
      updateAudience();
      form.append(people);
      const time = control(form, "send-at", "Send date and time (" + zone + ")");
      time.type = "datetime-local";
      if (item.send_at) {
        const d = new Date(item.send_at);
        time.value = new Date(d.getTime() - d.getTimezoneOffset() * 60000)
          .toISOString()
          .slice(0, 16);
      }
      const actions = node("div", null, "mail-actions");
      const preview = node("section");
      const status = node("p");
      status.setAttribute("role", "status");
      const save = (op) => {
        if (!form.reportValidity()) return;
        const scheduled = op === "schedule";
        const date = new Date(time.value);
        if (scheduled && !(date.getTime() > Date.now())) {
          status.textContent = "Choose a future date and time.";
          time.focus();
          return;
        }
        performWrite(
          form,
          {
            // An older API must reject a targeted send rather than silently drop its filter.
            action: filter.value === "all" ? "council-mail" : "council-mail-filtered",
            audience_filter: filter.value,
            op,
            id: op === "test" ? crypto.randomUUID() : id,
            revision: op === "test" ? 0 : revision,
            subject: subject.value.trim(),
            body: body.value.trim(),
            send_at: scheduled ? date.toISOString() : null,
            excluded: [...excluded],
          },
          () => {
            if (op === "test")
              status.textContent =
                "Test queued for your sign-in email. Check the list for its status.";
            else loadView();
          }
        );
      };
      const review = button(
        "Preview email",
        () => {
          if (!form.reportValidity()) return;
          const heading = node("h3", subject.value.trim());
          heading.tabIndex = -1;
          const send = button(
            item.state === "scheduled" ? "Update schedule" : "Schedule email",
            () => save("schedule"),
            true
          );
          send.disabled = !ready || !time.value || !selected.length;
          preview.replaceChildren(
            heading,
            node("p", body.value.trim(), "mail-copy"),
            node("p", "To stop receiving council invitations, reply with “unsubscribe”."),
            node(
              "p",
              time.value
                ? when(time.value) + " · " + zone + " · " + new Date(time.value).toUTCString()
                : "Choose a send time above to schedule."
            ),
            node(
              "p",
              filters.get(filter.value) + " · " + count.textContent + ". Eligibility, progress and exclusions are checked again when sending starts."
            ),
            node("p", selected.length ? selected.map((person) => person.name).join(", ") : "Change the audience to schedule this email.", "help"),
            send
          );
          heading.focus();
        },
        true
      );
      const test = button("Send test to me", () => save("test"));
      test.disabled = !ready;
      actions.append(
        review,
        test,
        button(item.state === "scheduled" ? "Move to drafts" : "Save draft", () => save("draft")),
        button("Discard edits", () => loadView())
      );
      form.oninput = form.onchange = () => {
        preview.replaceChildren();
        status.textContent = "";
      };
      form.onsubmit = (event) => {
        event.preventDefault();
        review.click();
      };
      form.append(actions, preview, status);
      root.append(form);
      subject.focus();
    }
    function offline() {
      return node("p", messages.mail_offline);
    }
    if (!ready) root.append(offline());
    root.append(
      node(
        "p",
        "Approved and legacy-active individuals only. Paused and ended memberships are excluded."
      ),
      button("Write email", () => compose(), true),
      button("Refresh status", () => loadView()),
      node("h2", "Your emails")
    );
    if (!items.length) root.append(node("p", "No drafts or scheduled emails yet."));
    for (const item of items) {
      const card = node("article", null, "detail-card");
      const details = node("details");
      details.append(
        node("summary", (item.test ? "Test · " : "") + item.subject),
        node("p", item.body, "mail-copy")
      );
      card.append(
        details,
        node("p", label(item.state) + (item.send_at ? " · " + when(item.send_at) + " " + zone : ""))
      );
      if (!item.test) card.append(node("p", filters.get(item.audience_filter ?? "all"), "help"));
      if (Number.isInteger(item.total))
        card.append(
          node(
            "p",
            item.accepted +
              " of " +
              item.total +
              " accepted by Resend · " +
              item.delivered +
              " delivered · " +
              item.bounced +
              " bounced"
          )
        );
      if (item.state === "failed")
        card.append(
          node("p", item.total === 0 ? "No eligible recipients remained when sending started." : "Check the audience and Resend activity before arranging another send.")
        );
      if (!item.test && ["draft", "scheduled"].includes(item.state)) {
        card.append(button("Edit email", () => compose(item)));
        if (item.state === "scheduled") {
          const status = node("p");
          status.setAttribute("role", "status");
          card.append(
            button("Cancel send", () => {
              if (confirm("Cancel this scheduled email?"))
                performWrite(
                  card,
                  {
                    action: "council-mail",
                    op: "cancel",
                    id: item.id,
                    revision: item.revision,
                  },
                  () => loadView()
                );
            }),
            status
          );
        }
      }
      root.append(card);
    }
  }
  function renderMessages(data, detail) {
    const root = $("messages");
    if (detail) {
      const item = data.message;
      root.append(link("← Back to messages", "#messages"));
      const card = node("article", null, "detail-card");
      card.append(
        node("h2", item.subject),
        node("p", `${item.name} · ${date(item.submitted_at)}`, "muted"),
      );
      const email = node("p", item.email);
      const reply = link(
        "Reply by email",
        `mailto:${encodeURIComponent(item.email)}?subject=${encodeURIComponent("Re: " + item.subject)}`,
      );
      const message = node("p", item.message);
      message.style.whiteSpace = "pre-wrap";
      message.style.overflowWrap = "anywhere";
      card.append(
        email,
        message,
        reply,
        node("p", "Telegram: " + label(item.notification_state), "help"),
      );
      root.append(card);
      return;
    }
    root.append(
      node(
        "p",
        `${data.total} ${data.total === 1 ? "message" : "messages"} · newest first`,
        "help",
      ),
    );
    if (!data.items.length) root.append(node("p", "No messages yet.", "empty"));
    for (const item of data.items) {
      const row = node("article", null, "application-row"),
        identity = node("div");
      identity.append(
        link(item.subject, `#messages/${item.id}`),
        node("p", item.name),
      );
      row.append(
        identity,
        node("span", "Telegram: " + label(item.notification_state), "badge"),
        node("p", date(item.submitted_at), "muted"),
      );
      root.append(row);
    }
    if (data.total > 25) {
      const controls = node("div", null, "pagination");
      for (const [text, delta] of [
        ["Previous", -25],
        ["Next", 25],
      ]) {
        const button = node("button", text, "secondary");
        button.type = "button";
        button.disabled =
          delta < 0
            ? messageOffset === 0
            : messageOffset + data.items.length >= data.total;
        button.addEventListener("click", () => {
          messageOffset += delta;
          loadView();
        });
        controls.append(button);
      }
      root.append(controls);
    }
  }
  async function loadView({ focusHeading = true } = {}) {
    clearTimeout(filterTimer);
    if (!signedIn) return;
    closeMenu();
    clearPrivateData();
    const current = generation;
    const route = location.hash.slice(1),
      detailId = route.startsWith("applications/") ? route.split("/")[1] : null;
    const [resource, contentId, sourceApplicationId] = route.split("/");
    const mail = resource === "communications";
    $("communications").hidden = !mail;
    const inbox = resource === "messages";
    $("messages").hidden = !inbox;
    const members = resource === "members";
    const managing = ["seeds", "contributions"].includes(resource);
    $("content-management").hidden = !managing;
    $("queue").hidden = mail || inbox || managing || members || !!detailId;
    $("members").hidden = !members;
    $("detail").hidden = !detailId;
    $("pagination").hidden = true;
    $("view-title").textContent = inbox
      ? contentId
        ? "Contact message"
        : "Messages"
      : managing
        ? label(resource)
        : members
          ? "Members"
          : detailId
            ? "Membership request"
            : "Membership requests";
    $("view-description").textContent = inbox
      ? "Private messages sent through the About and Podcast pages. Reply using your email app."
      : managing
        ? "New items publish immediately. Hide or restore them as needed."
        : members
          ? "Select a member to update their onboarding checklist or review their profile."
          : "Review applications and follow up with applicants.";
    for (const section of [
      "applications",
      "members",
      "seeds",
      "contributions",
      "messages",
      "communications",
    ])
      $("nav-" + section).removeAttribute("aria-current");
    (mail ? $("nav-communications") : inbox
      ? $("nav-messages")
      : managing
        ? $("nav-" + resource)
        : members
          ? $("nav-members")
          : $("nav-applications")
    ).setAttribute("aria-current", "page");
    $("load-message").textContent = "Loading…";
    try {
      if (mail) {
        $("view-title").textContent = "Communications";
        $("view-description").textContent = "Email individual members and review your previous sends.";
        const data = await api({ resource });
        if (current !== generation || !signedIn) return;
        renderMail(data);
        $("load-message").textContent = "";
        if (focusHeading && !menuIsOpen()) $("view-title").focus();
        return;
      }
      if (inbox) {
        const data = await api(
          contentId
            ? { resource: "message", id: contentId }
            : { resource: "messages", offset: messageOffset },
        );
        if (current !== generation || !signedIn) return;
        renderMessages(data, !!contentId);
        $("load-message").textContent = "";
        if (focusHeading && !menuIsOpen()) $("view-title").focus();
        return;
      }
      if (members) {
        const [memberData, detail, source] = await Promise.all([
          api({ resource: "members" }),
          contentId && contentId !== "new"
            ? api({ resource: "member", id: contentId })
            : null,
          contentId === "new" && sourceApplicationId
            ? api({ resource: "application", id: sourceApplicationId })
            : null,
        ]);
        if (current !== generation || !signedIn) return;
        $("member-list").className = contentId
          ? "member-detail"
          : "member-directory";
        if (source?.application.member_id) {
          location.replace("#members/" + source.application.member_id);
          return;
        }
        if (contentId) {
          $("view-title").textContent =
            detail?.member.name || "Create a draft profile";
          $("view-description").textContent =
            "Application approval, membership standing, and public visibility are managed separately.";
          membershipUI.renderMember(
            $("member-list"),
            detail,
            memberData,
            source,
          );
        } else renderMembers(memberData);
        $("load-message").textContent = "";
        if (focusHeading && !menuIsOpen()) $("view-title").focus();
        return;
      }
      if (managing) {
        if (contentId) {
          const [data, memberData] = await Promise.all([
            contentId === "new" && resource === "contributions"
              ? null
              : api({ resource: "content", kind: resource, id: contentId }),
            resource === "contributions" ? api({ resource: "members" }) : null,
          ]);
          if (current !== generation || !signedIn) return;
          renderContentDetail(resource, data, memberData);
        } else {
          const data = await api({ resource, ...contentFilters[resource] });
          if (current !== generation || !signedIn) return;
          renderContentList(resource, data);
        }
        $("load-message").textContent = "";
        if (focusHeading && !menuIsOpen()) $("view-title").focus();
        return;
      }
      const params = detailId
        ? { resource: "application", id: detailId }
        : { resource: "applications", ...filters, offset };
      const [data, memberData] = await Promise.all([
        api(params),
        detailId ? api({ resource: "members" }) : null,
      ]);
      if (current !== generation || !signedIn) return;
      if (detailId) renderDetail(data, memberData);
      else renderQueue(data);
      $("load-message").textContent = "";
      if (focusHeading && !menuIsOpen()) $("view-title").focus();
    } catch (error) {
      if (current !== generation) return;
      if ([401, 403].includes(error.status) && error.code !== "mail_permission_required") {
        showLogin(error.message);
        $("email").focus();
        return;
      }
      $("load-message").textContent = error.status
        ? error.message
        : "The connection failed. Your review data could not be loaded. Try again.";
      $("retry").hidden = false;
    }
  }
  function applyFilters() {
    clearTimeout(filterTimer);
    for (const key of Object.keys(filters)) filters[key] = $(key).value.trim();
    offset = 0;
    loadView({ focusHeading: false });
  }
  $("filters").addEventListener("submit", (event) => {
    event.preventDefault();
    applyFilters();
  });
  for (const id of ["type", "state"])
    $(id).addEventListener("change", applyFilters);
  function scheduleSearch(event) {
    clearTimeout(filterTimer);
    if (!event.isComposing) filterTimer = setTimeout(applyFilters, 250);
  }
  $("search").addEventListener("input", scheduleSearch);
  $("search").addEventListener("compositionstart", () => {
    clearTimeout(filterTimer);
  });
  $("search").addEventListener("compositionend", scheduleSearch);
  $("previous").addEventListener("click", () => {
    offset = Math.max(0, offset - 25);
    loadView();
  });
  $("next").addEventListener("click", () => {
    offset += 25;
    loadView();
  });
  $("retry").addEventListener("click", loadView);
  window.addEventListener("hashchange", loadView);
  async function checkSession() {
    const current = generation;
    try {
      const data = await api({ resource: "session" });
      if (current === generation) {
        if (signedIn) $("signed-in").textContent = data.user.email;
        else showWorkspace(data.user);
      }
    } catch (error) {
      if (current === generation)
        showLogin(error.status === 401 ? "" : error.message);
    }
  }
  // Clear sensitive DOM before a page can enter the back/forward cache.
  window.addEventListener("pagehide", () => {
    showLogin();
  });
  window.addEventListener("pageshow", (event) => {
    if (event.persisted) checkSession();
  });
  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState === "visible" && signedIn) checkSession();
  });
  checkSession();
})();
