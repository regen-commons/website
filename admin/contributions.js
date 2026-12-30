// Steward-only contribution workspace. Draft values never enter browser storage.
window.createContributions = function ({
  node,
  link,
  label,
  control,
  performWrite,
  loadView,
  api,
}) {
  const types = [
    "Knowledge",
    "Infrastructure",
    "Technology",
    "Brand & IP",
    "Governance & Legal",
    "Coordination",
  ];
  const stages = ["Seed", "Sprout", "Flowering", "Tree"];
  const capitals = [
    ["Intellectual", "Research, methods, software and knowledge"],
    ["Social", "Relationships, networks and introductions"],
    ["Material", "Tools, infrastructure and physical resources"],
    ["Financial", "Grants, funding and treasury contributions"],
    ["Cultural", "Shared traditions, stories and practices"],
    ["Experiential", "Practical skills and lived experience"],
    ["Living", "Land, ecosystems and living systems"],
    ["Spiritual", "Care, presence and shared purpose"],
  ];
  const tiers = [
    ["Tier 1 · Indexed", "Listed here. The steward keeps control."],
    ["Tier 2 · Member-Privileged", "Members get preferred access."],
    ["Tier 3 · Licensed", "Shared under a license with reciprocity terms."],
    ["Tier 4 · Fully Contributed", "Held and stewarded by the commons."],
  ];
  const fields = {
    title: "Title",
    description: "Description",
    contribution_type: "Type",
    stage: "Stage",
    tags: "Tags",
    links: "Links",
    capital_forms: "Forms of capital",
    tier: "Tier",
    contributor_ids: "Contributors",
    terms: "Terms",
    license: "License",
  };
  const el = (tag, cls, ...children) => {
    const result = node(tag, null, cls);
    result.append(...children);
    return result;
  };
  const div = (cls, ...children) => el("div", cls, ...children);
  const note = (text) => node("p", text, "help");
  const badge = (text, kind = "") => node("span", text, "co-chip " + kind);
  const button = (text, fn, cls = "secondary") => {
    const b = node("button", text, cls);
    b.type = "button";
    b.addEventListener("click", fn);
    return b;
  };
  function select(parent, id, name, options, value = "") {
    const field = node("div", null, "editor-field");
    const caption = node("label", name);
    const input = node("select");
    caption.htmlFor = input.id = id;
    input.name = id;
    for (const [key, title] of options) input.add(new Option(title, key));
    if (value && !options.some(([key]) => key === value)) input.add(new Option(value, value));
    input.value = value;
    field.append(caption, input);
    parent.append(field);
    return input;
  }
  function tierGroup(tier) {
    const i = tiers.findIndex(([key]) => key === tier);
    return i < 0 ? "" : i < 2 ? "Indexed" : "Within the commons";
  }
  function issues(r, people) {
    const flags = [];
    if (!people.length) flags.push("No public credit");
    if (!r.tier) flags.push("Missing tier");
    if (!r.capital_forms?.length) flags.push("No capital forms");
    if (r.tier === tiers[3][0] && /\bpledge(?:d)? to\b/i.test(r.terms || ""))
      flags.push("Check pledge");
    return flags;
  }
  function profileMap(members) {
    return new Map(members.map((m) => [m.id, m]));
  }
  function publicNames(ids, profiles) {
    return ids
      .map((id) => profiles.get(id))
      .filter((m) => m?.publication_state === "published")
      .map((m) => m.name.trim());
  }
  // Page through the authenticated list so filters include every record.
  async function getList(active) {
    const items = [];
    do {
      const page = await api({ resource: "contributions", offset: items.length });
      if (!active()) return [];
      items.push(...page.items);
      if (!page.items.length || items.length >= page.total) break;
    } while (active());
    return items;
  }
  function list(root, items, directory) {
    const profiles = profileMap(directory.members);
    const links = new Map();
    for (const { contribution_id: id, member_id: mid } of directory.contributionMembers) {
      if (!links.has(id)) links.set(id, []);
      links.get(id).push(mid);
    }
    const records = items.map((item) => {
      const data = item.draft_payload || item;
      const ids = data.contributor_ids || links.get(item.id) || [];
      const people = publicNames(ids, profiles);
      const draft = !!item.draft_payload || item.publication_state === "draft";
      return {
        item,
        data,
        people,
        draft,
        flags: issues(data, people),
        search: [
          item.title,
          data.title,
          ...ids.map((id) => profiles.get(id)?.name),
          ...(data.tags || []),
        ]
          .join(" ")
          .toLowerCase(),
      };
    });
    const bar = div("co-row");
    const add = link("+ Add contribution", "#contributions/new");
    add.className = "co-add";
    bar.append(
      note(
        records.length +
          " entries · " +
          records.filter((x) => x.draft).length +
          " with drafts · " +
          records.filter((x) => x.flags.length).length +
          " to review"
      ),
      add
    );
    const filters = div("co-filters");
    const query = control(filters, "contribution-query", "Search", "", { max: 100 });
    query.type = "search";
    query.placeholder = "Title, tag or contributor";
    const state = select(filters, "co-state", "Visibility", [
      ["", "All entries"],
      ["draft", "With drafts"],
      ["published", "Published"],
      ["hidden", "Hidden"],
    ]);
    const flag = select(filters, "co-issue", "Review", [
      ["", "All checks"],
      ...["No public credit", "Missing tier", "No capital forms", "Check pledge"].map((t) => [
        t,
        t,
      ]),
    ]);
    const results = div("co-records"),
      count = note("");
    count.setAttribute("role", "status");
    const pager = div("pagination");
    let offset = 0;
    function draw() {
      const filtered = records.filter(
        (r) =>
          r.search.includes(query.value.trim().toLowerCase()) &&
          (!state.value ||
            (state.value === "draft" ? r.draft : r.item.publication_state === state.value)) &&
          (!flag.value || r.flags.includes(flag.value))
      );
      results.replaceChildren();
      pager.replaceChildren();
      count.textContent = filtered.length
        ? "Showing " +
          (offset + 1) +
          "–" +
          Math.min(offset + 25, filtered.length) +
          " of " +
          filtered.length
        : "No contributions match these filters.";
      if (filtered.length)
        results.append(
          div(
            "co-record co-columns",
            ...["Contribution", "Credit on publish", "Tier", "Review"].map((s) => node("strong", s))
          )
        );
      for (const { item, data, people, draft, flags } of filtered.slice(offset, offset + 25)) {
        const name = link(data.title, "#contributions/" + item.id);
        const identity = div(
          "co-id",
          name,
          note([data.contribution_type, data.stage].filter(Boolean).join(" · "))
        );
        const status = div("co-chips", badge(label(item.publication_state)));
        if (draft && item.publication_state !== "draft")
          status.append(badge("Draft changes", "co-warn"));
        identity.append(status);
        const credit = div(
          "",
          people.length
            ? people[0] + (people.length > 1 ? " + " + (people.length - 1) : "")
            : "None shown"
        );
        const tier = div("", data.tier || "Not assigned", note(tierGroup(data.tier)));
        results.append(
          el(
            "article",
            "co-record",
            identity,
            credit,
            tier,
            div(
              "co-chips",
              ...(flags.length ? flags.map((f) => badge(f, "co-warn")) : [badge("No flags")])
            )
          )
        );
      }
      if (filtered.length > 25)
        for (const [name, delta] of [
          ["Previous", -25],
          ["Next", 25],
        ]) {
          const b = button(name, () => {
            offset += delta;
            draw();
            query.focus();
          });
          b.disabled = offset + delta < 0 || offset + delta >= filtered.length;
          pager.append(b);
        }
    }
    filters.addEventListener("input", () => {
      offset = 0;
      draw();
    });
    root.append(bar, filters, count, results, pager);
    draw();
  }
  function linkEditor(initial, changed) {
    const rows = (initial || []).map(({ label, url }) => ({ label, url }));
    const list = div("co-link-list");
    let editing = rows[0];
    const add = button(
      "+ Add link",
      () => {
        if (!valid()) return;
        editing = { label: "", url: "" };
        rows.push(editing);
        draw();
        changed();
      },
      "text-button"
    );
    const panel = div(
      "co-panel co-links",
      div("co-row", node("h2", "Links"), add),
      note("The first link appears on the card. All links appear in the expanded view."),
      list
    );
    function problem(entry) {
      if (!entry.label.trim()) return "Enter a link label.";
      const href = ContributionLinks.address(entry.url.trim());
      if (!href) return "Enter a web address starting with https:// or http://.";
      if (rows.some((r) => r !== entry && ContributionLinks.address(r.url.trim()) === href))
        return "This address is already listed.";
      return "";
    }
    function valid() {
      const bad = editing && problem(editing) ? editing : rows.find((r) => problem(r));
      if (!bad) return true;
      if (editing !== bad) {
        editing = bad;
        draw();
      }
      const field = panel.querySelector(
        bad.label.trim() ? '[name="link-url"]' : '[name="link-label"]'
      );
      field.setCustomValidity(problem(bad));
      field.reportValidity();
      return false;
    }
    function draw(focus = true) {
      list.replaceChildren();
      add.disabled = rows.length >= 20;
      if (!rows.length) list.append(note("Add a website, document or repository."));
      rows.forEach((entry, i) => {
        const tools = div("co-link-tools");
        const info = div("co-link-info");
        const card = div("co-link", div("co-row", info, tools));
        if (i === 0) info.append(badge("Primary"));
        function tool(text, name, action, disabled = false) {
          const b = button("", action, "co-cross");
          const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
          const path = document.createElementNS(svg.namespaceURI, "path");
          svg.setAttribute("viewBox", "0 0 24 24");
          svg.setAttribute("aria-hidden", "true");
          path.setAttribute("d", text);
          svg.append(path);
          b.append(svg);
          b.title = name;
          b.setAttribute("aria-label", name);
          b.disabled = disabled;
          tools.append(b);
        }
        function move(to) {
          [rows[i], rows[to]] = [rows[to], rows[i]];
          draw(false);
          list.children[to].querySelector("button:not(:disabled)").focus();
          changed();
        }
        const name = "link " + (i + 1);
        tool("M6 15l6-6 6 6", "Move " + name + " up", () => move(i - 1), i === 0);
        tool("M6 9l6 6 6-6", "Move " + name + " down", () => move(i + 1), i === rows.length - 1);
        if (editing !== entry) {
          info.prepend(node("strong", entry.label));
          info.append(note(entry.url.replace(/^https?:\/\//i, "")));
          tool("M15 5l4 4M4 20l4-1L20 7a2.8 2.8 0 0 0-4-4L4 15z", "Edit " + name, () => {
            if (!valid()) return;
            editing = entry;
            draw();
          });
        } else {
          if (i) info.append(node("strong", "Link " + (i + 1)));
          const caption = control(card, "link-label", "Link label", entry.label, { max: 80 });
          const address = control(card, "link-url", "URL", entry.url, { max: 2048 });
          address.type = "url";
          address.placeholder = "https://";
          caption.placeholder = "Explore the project";
          const test = div("co-test");
          function refresh() {
            caption.setCustomValidity("");
            address.setCustomValidity("");
            entry.label = caption.value;
            entry.url = address.value;
            const a = ContributionLinks.external({ label: "Test link", url: address.value.trim() });
            test.replaceChildren(...(a ? [a] : []));
          }
          caption.oninput = address.oninput = refresh;
          refresh();
          card.append(
            div(
              "co-row",
              test,
              button(
                "Done",
                () => {
                  if (!valid()) return;
                  editing = null;
                  draw(false);
                  list.children[i].querySelector('[aria-label^="Edit"]').focus();
                },
                "text-button"
              )
            )
          );
        }
        tool("M6 6l12 12M6 18 18 6", "Remove " + name, () => {
          rows.splice(i, 1);
          if (editing === entry) editing = null;
          draw(false);
          add.focus();
          changed();
        });
        list.append(card);
      });
      if (focus) list.querySelector("input")?.focus();
    }
    draw(false);
    return {
      panel,
      valid,
      values: () => rows.map(({ label, url }) => ({ label: label.trim(), url: url.trim() })),
    };
  }
  function editor(data, directory) {
    const item = data?.item;
    const hidden = item?.publication_state === "hidden",
      published = item?.publication_state === "published";
    const profiles = profileMap(directory.members);
    const current = { ...item, contributor_ids: data?.contributor_ids || [] };
    const source = item?.draft_payload || current;
    const form = node("form", null, "co-editor");
    const main = div("co-grid"),
      left = div("co-stack"),
      right = div("co-stack");
    const dialog = node("dialog", null, "co-dialog");
    dialog.setAttribute("aria-labelledby", "co-dialog-title");
    function open(title, ...children) {
      const h = node("h2", title);
      h.id = "co-dialog-title";
      const close = button("Close", () => dialog.close(), "text-button");
      dialog.replaceChildren(div("co-row", h, close), ...children);
      dialog.showModal();
    }
    function heading(text) {
      return node("h2", text);
    }
    const titlePanel = div("co-fields");
    const details = el(
      "details",
      "co-panel co-basics",
      node("summary", "Contribution details"),
      titlePanel
    );
    details.open = true;
    details.addEventListener(
      "invalid",
      () => {
        details.open = true;
      },
      true
    );
    const title = control(titlePanel, "title", "Title", source.title, { max: 200, required: true });
    const description = control(titlePanel, "description", "Description", source.description, {
      max: 10000,
      multiline: true,
    });
    const pair = div("co-pair");
    const type = select(
      pair,
      "contribution_type",
      "Type",
      [["", "Choose type"], ...types.map((v) => [v, v])],
      source.contribution_type || ""
    );
    const stage = select(
      pair,
      "stage",
      "Stage",
      [["", "Choose stage"], ...stages.map((v) => [v, v])],
      source.stage || ""
    );
    const tags = new Set(source.tags || []),
      tokens = div("co-chips");
    const tagWrap = div("co-tags"),
      tag = control(tagWrap, "tag", "Tags", "", { max: 80 });
    tag.placeholder = "Add a tag";
    tag.before(tokens);
    tagWrap.append(note("Press Enter or comma to add a tag."));
    function showTags() {
      tokens.replaceChildren();
      for (const t of tags) {
        const remove = button(
          "×",
          () => {
            tags.delete(t);
            tag.setCustomValidity("");
            showTags();
            tag.focus();
            update();
          },
          "co-cross"
        );
        remove.setAttribute("aria-label", "Remove tag " + t);
        tokens.append(el("span", "co-chip", t, remove));
      }
    }
    function addTags() {
      const added = tag.value
        .split(",")
        .map((v) => v.trim())
        .filter(Boolean);
      const next = new Set([...tags, ...added]);
      if (next.size > 20) {
        tag.setCustomValidity("Use up to 20 tags.");
        tag.reportValidity();
        return;
      }
      added.forEach((v) => tags.add(v));
      tag.value = "";
      showTags();
      update();
    }
    tag.oninput = () => tag.setCustomValidity("");
    tag.onkeydown = (e) => {
      if (!e.isComposing && ["Enter", ","].includes(e.key)) {
        e.preventDefault();
        addTags();
      }
    };
    tag.onblur = () => {
      if (tag.value.trim()) addTags();
    };
    showTags();
    titlePanel.append(pair, tagWrap);
    const selected = new Set(source.contributor_ids || []);
    const people = div("co-people"),
      creditNote = note("");
    function person(id, action) {
      const m = profiles.get(id),
        visible = m?.publication_state === "published";
      return div(
        "co-person",
        div(
          "",
          node("strong", m?.name?.trim() || "Profile unavailable"),
          note(m ? label(m.member_type) : "Check this link")
        ),
        badge(visible ? "Public" : "Private", visible ? "" : "co-warn"),
        action
      );
    }
    function credits() {
      people.replaceChildren();
      for (const id of selected) {
        const remove = button(
          "×",
          () => {
            selected.delete(id);
            credits();
            add.focus();
            update();
          },
          "co-cross"
        );
        remove.setAttribute("aria-label", "Remove " + (profiles.get(id)?.name || "contributor"));
        people.append(person(id, remove));
      }
      const visible = publicNames([...selected], profiles);
      creditNote.textContent =
        visible.length < selected.size
          ? "Private profiles stay linked but their names will not appear on the public card."
          : "Only published profiles appear in public credits.";
    }
    const add = button(
      "+ Add contributor",
      () => {
        const next = new Set(selected);
        const wrap = div("co-fields");
        const q = control(wrap, "name-query", "Search members and organizations", "", { max: 100 });
        q.type = "search";
        q.placeholder = "Enter a name";
        const options = div("co-options"),
          summary = note("");
        function listPeople() {
          options.replaceChildren();
          const matches = directory.members
            .filter((m) => m.name.toLowerCase().includes(q.value.trim().toLowerCase()))
            .sort((a, b) => a.name.localeCompare(b.name));
          options.dataset.total = String(matches.length);
          if (!matches.length) options.append(note("No matches. Try a different name."));
          for (const m of matches.slice(0, 8)) {
            const b = button("", () => {
              if (next.has(m.id)) next.delete(m.id);
              else next.add(m.id);
              sync();
            });
            b.dataset.member = m.id;
            b.setAttribute("aria-label", "Select " + m.name);
            options.append(person(m.id, b));
          }
          sync();
        }
        function sync() {
          summary.textContent =
            next.size +
            " of 50 selected · " +
            options.dataset.total +
            " matches" +
            (Number(options.dataset.total) > 8
              ? " · Showing the first 8. Narrow your search."
              : "");
          for (const b of options.querySelectorAll("button")) {
            const on = next.has(b.dataset.member);
            b.textContent = on ? "Selected" : "Add";
            b.setAttribute("aria-pressed", String(on));
            b.disabled = !on && next.size >= 50;
          }
        }
        q.oninput = listPeople;
        q.onkeydown = (e) => {
          if (e.key === "Enter") e.preventDefault();
        };
        wrap.append(
          summary,
          options,
          button(
            "Done",
            () => {
              selected.clear();
              next.forEach((id) => selected.add(id));
              credits();
              dialog.close();
              update();
            },
            ""
          )
        );
        listPeople();
        open("Choose contributors", wrap);
        q.focus();
      },
      "text-button"
    );
    const creditPanel = div(
      "co-panel",
      div("co-row", heading("Contributors"), add),
      people,
      creditNote
    );
    credits();
    const extra = el("details", "co-panel", node("summary", "Terms & license"));
    const terms = control(extra, "terms", "Terms", source.terms, { multiline: true, max: 10000 });
    const license = control(extra, "license", "License", source.license, { max: 200 });
    const resources = linkEditor(source.links ?? current.links, update);
    left.append(details, resources.panel, creditPanel, extra);
    function choice(kind, key, value, checked, content) {
      const input = node("input");
      input.type = kind;
      input.name = key;
      input.value = value;
      input.checked = checked;
      return el("label", "co-choice", input, content);
    }
    const cap = el("fieldset", "co-panel", node("legend", "Forms of capital"));
    const count = note("");
    cap.append(
      div(
        "co-row",
        count,
        button(
          "Definitions",
          () =>
            open(
              "Forms of capital",
              ...capitals.map(([name, meaning]) =>
                el("p", "", node("strong", name + " · "), meaning)
              )
            ),
          "text-button"
        )
      )
    );
    const grid = div("co-capitals");
    const existing = source.capital_forms || [];
    for (const capital of new Set([...capitals.map((c) => c[0]), ...existing])) {
      const glyph = node("span", capital.slice(0, 2), "co-glyph");
      glyph.setAttribute("aria-hidden", "true");
      grid.append(
        choice(
          "checkbox",
          "capital_forms",
          capital,
          existing.includes(capital),
          el("span", "co-cap", glyph, capital)
        )
      );
    }
    cap.append(grid);
    const tier = el(
      "fieldset",
      "co-panel",
      node("legend", "Contribution tier"),
      note("Choose the terms that apply today.")
    );
    const tierGrid = div("co-tiers");
    for (const i of [0, 2]) {
      const column = div("co-tier", node("p", i ? "Within the commons" : "Indexed", "eyebrow"));
      for (const [name, meaning] of tiers.slice(i, i + 2)) {
        column.append(
          choice(
            "radio",
            "tier",
            name,
            source.tier === name,
            el("span", "", node("strong", name.replace("Tier ", "")), node("small", meaning))
          )
        );
      }
      tierGrid.append(column);
    }
    tier.append(tierGrid);
    if (source.tier && !tierGroup(source.tier))
      tier.append(choice("radio", "tier", source.tier, true, "Existing value · " + source.tier));
    const tierStatus = note("");
    const clear = button(
      "Clear tier",
      () => {
        for (const radio of tier.querySelectorAll("input")) radio.checked = false;
        update();
      },
      "text-button"
    );
    tier.append(div("co-row", tierStatus, clear));
    right.append(cap, tier);
    main.append(left, right);
    const hint = note(""),
      status = note("");
    status.setAttribute("role", "status");
    const action = hidden
      ? "Apply to hidden entry"
      : published
        ? "Publish changes"
        : "Publish contribution";
    const save = button("Save draft", () => submit(true));
    const review = button("Review changes", () => inspect(true), "");
    const preview = button("Public preview", () => inspect(false));
    const head = div(
      "co-row co-head",
      link("← Back to contributions", "#contributions"),
      div(
        "co-chips",
        badge(label(item?.publication_state || "New")),
        ...(item?.draft_payload && item.publication_state !== "draft"
          ? [badge("Saved draft", "co-warn")]
          : [])
      ),
      preview
    );
    form.append(
      head,
      main,
      div("co-save", div("", hint, status), div("co-buttons", save, review)),
      dialog
    );
    const values = () => ({
      title: title.value.trim(),
      description: description.value.trim(),
      contribution_type: type.value,
      stage: stage.value,
      terms: terms.value.trim(),
      license: license.value.trim(),
      tags: [...tags],
      links: resources.values(),
      capital_forms: [...grid.querySelectorAll(":checked")].map((x) => x.value),
      tier: tier.querySelector(":checked")?.value || "",
      contributor_ids: [...selected],
    });
    const diff = (a, b) =>
      Object.keys(fields).filter((k) => {
        if (k === "links") {
          const ordered = (list = []) => list.map(({ label, url }) => [label, url]);
          return JSON.stringify(ordered(a[k])) !== JSON.stringify(ordered(b?.[k]));
        }
        if (Array.isArray(a[k]))
          return JSON.stringify([...a[k]].sort()) !== JSON.stringify([...(b?.[k] || [])].sort());
        return a[k] !== (b?.[k] || "").trim();
      });
    const saved = values();
    function update() {
      const payload = values(),
        changes = diff(payload, saved);
      count.textContent = payload.capital_forms.length + " selected · Choose all that apply";
      clear.hidden = !payload.tier;
      tierStatus.textContent =
        tierGroup(payload.tier) || (payload.tier ? "Existing tier" : "Tier not assigned");
      hint.textContent = changes.length
        ? changes.length + " unsaved " + (changes.length === 1 ? "field" : "fields")
        : item?.draft_payload || item?.publication_state === "draft"
          ? "Draft saved · Only stewards can see these edits."
          : published
            ? "Published · Save a draft to keep edits private."
            : hidden
              ? "Hidden · Editing keeps this entry hidden."
              : "New · Private until published.";
      save.disabled = !changes.length;
      review.disabled =
        !!item && item.publication_state !== "draft" && !item.draft_payload && !changes.length;
    }
    const requests = new Map();
    function submit(draft) {
      if (!title.value.trim()) {
        title.value = "";
        title.reportValidity();
        return;
      }
      if (!resources.valid() || !form.reportValidity()) return;
      const action = draft ? "save-contribution-draft" : "publish-contribution";
      if (!requests.has(action)) requests.set(action, crypto.randomUUID());
      performWrite(
        form,
        {
          action,
          request_id: requests.get(action),
          ...(item ? { id: item.id, revision: item.revision } : {}),
          payload: values(),
        },
        (result) => {
          const hash = "#contributions/" + result.id;
          if (location.hash === hash) loadView();
          else location.hash = hash;
        }
      );
    }
    function describe(key, value) {
      if (key === "links")
        return (
          (value || [])
            .map((r, i) => (i ? i + 1 : "Primary") + " · " + r.label + " (" + r.url + ")")
            .join("\n") || "None"
        );
      if (key === "contributor_ids")
        return (
          (value || []).map((id) => profiles.get(id)?.name || "Unavailable profile").join(", ") ||
          "None"
        );
      return (Array.isArray(value) ? value.join(", ") : value) || "None";
    }
    function inspect(reviewing) {
      if (!resources.valid() || (reviewing && !form.reportValidity())) return;
      const v = values(),
        people = publicNames(v.contributor_ids, profiles);
      const preview = div(
        "co-preview",
        heading(v.title || "Untitled contribution"),
        el("p", "", ContributionLinks.inline(v.description)),
        note(people.length ? "Contributed by " + people.join(", ") : "Contributed by None listed"),
        div(
          "co-chips",
          ...[v.contribution_type, ...v.capital_forms, v.tier, v.stage]
            .filter(Boolean)
            .map((t) => badge(t))
        )
      );
      if (v.links.length) preview.append(ContributionLinks.resources(v.links));
      if (v.terms)
        preview.append(el("p", "", node("strong", "Terms: "), ContributionLinks.inline(v.terms)));
      const content = [
        preview,
        note(
          "Only published profiles appear in public credits. Tags and license details are public through the API after publication, even though the map card omits them."
        ),
      ];
      if (!reviewing) {
        open("Public preview", ...content);
        return;
      }
      const comparison = item && item.publication_state !== "draft" ? current : {};
      const flags = issues(v, people);
      if (v.contributor_ids.length > people.length)
        flags.push("Private profiles omitted from public credit");
      if (flags.length) content.push(div("co-chips", ...flags.map((f) => badge(f, "co-warn"))));
      const changes = div("co-diff");
      for (const k of diff(v, comparison)) {
        const row = div("", node("strong", fields[k]));
        if (comparison.id) row.append(note("Before · " + describe(k, comparison[k])));
        row.append(node("p", (comparison.id ? "After · " : "") + describe(k, v[k])));
        changes.append(row);
      }
      content.push(
        changes,
        note(
          hidden
            ? "This replaces the saved content but keeps it hidden. Restore separately to publish."
            : "This will update the public library immediately and record first contributions for linked members."
        )
      );
      content.push(
        div(
          "co-buttons",
          button("Keep editing", () => dialog.close()),
          button(
            action,
            () => {
              dialog.close();
              submit(false);
            },
            ""
          )
        )
      );
      open("Review changes", ...content);
    }
    form.addEventListener("submit", (e) => e.preventDefault());
    form.addEventListener("input", update);
    update();
    return form;
  }
  return { getList, list, editor };
};
