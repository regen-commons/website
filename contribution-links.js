// Classic script shared by the public library and steward previews.
window.ContributionLinks = (() => {
  function address(value) {
    if (
      typeof value !== "string" ||
      value.length > 2048 ||
      !/^https?:\/\/[^\s/?#@\\]+(?:[/?#][^\s\\]*)?$/i.test(value)
    )
      return "";
    try {
      const url = new URL(value);
      return url.username || url.password ? "" : url.href;
    } catch {
      return "";
    }
  }

  function external({ label, url }, className = "contribution-link") {
    const href = address(url);
    if (!href || typeof label !== "string" || !label.trim()) return null;
    const a = document.createElement("a");
    a.href = href;
    a.target = "_blank";
    a.rel = "noopener noreferrer";
    a.className = className;
    a.textContent = label;
    a.title = href;
    const icon = document.createElement("span");
    icon.setAttribute("aria-hidden", "true");
    icon.textContent = "↗";
    a.append(icon);
    return a;
  }

  function resources(links) {
    const group = document.createElement("div");
    group.className = "contribution-resources";
    for (const item of Array.isArray(links) ? links : []) {
      if (!item) continue;
      const a = external(item);
      if (a) group.append(a);
    }
    return group;
  }

  // Treat stored prose as text. Keep trailing punctuation outside the anchor.
  function inline(text) {
    const fragment = document.createDocumentFragment();
    let start = 0;
    for (const match of text.matchAll(/\bhttps?:\/\/[^\s<>"“”]+/gi)) {
      let url = match[0].replace(/[.,;:!?'’\]]+$/, "");
      if (url.endsWith(")") && url.split(")").length > url.split("(").length)
        url = url.slice(0, -1);
      const a = external({ label: url, url }, "contribution-inline");
      // A pasted board or document URL is not confirmation of public sharing.
      // Stewards can still add a verified destination explicitly in Links.
      if (!a || /(^|\.)(miro\.com|docs\.google\.com|drive\.google\.com)\.?$/i.test(a.hostname))
        continue;
      fragment.append(text.slice(start, match.index), a);
      start = match.index + url.length;
    }
    fragment.append(text.slice(start));
    return fragment;
  }
  return { address, external, resources, inline };
})();
