import assert from "node:assert/strict";
import { once } from "node:events";
import { get } from "node:http";
import { readFile } from "node:fs/promises";
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { after, test } from "node:test";
import { pages, resolvePublicFile } from "../scripts/lib/site-files.js";

// Prove inherited integration configuration cannot turn local tests into live writes.
process.env.NOTION_TOKEN = "must-be-replaced";
process.env.NOTIFY_URL = "https://example.test/must-not-be-called";
process.env.NOTIFY_WEBHOOK_SECRET = "must-be-removed";
process.env.RESEND_API_KEY = "must-be-removed";
process.env.SUPABASE_URL = "https://must-not-be-called.example.test";
process.env.SUPABASE_PUBLISHABLE_KEY = "must-be-removed";
process.env.SUPABASE_SERVICE_ROLE_KEY = "must-be-removed";
process.env.SUPABASE_INTAKE_SECRET = "must-be-removed";
const { createLocalServer } = await import("../scripts/lib/local-server.js");
const server = createLocalServer();
server.listen(0, "127.0.0.1");
await once(server, "listening");
const base = `http://127.0.0.1:${server.address().port}`;
after(async () => {
  server.closeAllConnections();
  await new Promise((resolve) => server.close(resolve));
});
const request = (path, options) => fetch(base + path, options);
const post = (path, body) => request(path, {
  method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body),
});

test("fixture mode replaces credentials and reports its limits", async () => {
  assert.equal(process.env.NOTION_TOKEN, undefined);
  for (const key of ["NOTIFY_URL", "NOTIFY_WEBHOOK_SECRET", "RESEND_API_KEY", "SUPABASE_URL", "SUPABASE_PUBLISHABLE_KEY", "SUPABASE_SERVICE_ROLE_KEY", "SUPABASE_INTAKE_SECRET"]) assert.equal(process.env[key], undefined);
  assert.deepEqual(await (await request("/__dev/health")).json(), {
    ok: true, mode: "fixture", persistence: "memory", externalWrites: false,
  });
});

test("public links avoid retired hosts and point to existing sections", async () => {
  const markup = new Map();
  for (const file of pages) {
    const source = await readFile(new URL("../" + file, import.meta.url), "utf8");
    markup.set(file, source.replace(/<!--[\s\S]*?-->/g, ""));
  }
  for (const [file, html] of markup) {
    for (const [, href] of html.matchAll(/<a\b[^>]*?\bhref=["']([^"']+)["']/gi)) {
      const url = new URL(href, "https://regencommons.com/" + file);
      assert.doesNotMatch(url.hostname, /(^|\.)(notion\.(so|site|com)|portal\.opencivics\.co)$/i, file);
      if (url.origin !== "https://regencommons.com" || !url.hash) continue;
      const target = resolvePublicFile(url.pathname);
      const id = decodeURIComponent(url.hash.slice(1));
      // These hashes switch panels and views through JavaScript.
      if (target === "learn.html" && id === "plant") continue;
      if (target === "council.html" && markup.get(target).includes('id="nav-' + id + '"')) continue;
      assert.ok(markup.get(target)?.includes('id="' + id + '"'), file + " links to a missing section: " + href);
    }
  }
});

test("the launcher reports an occupied port and preserves the existing server", async () => {
  const child = spawnSync(process.execPath, [fileURLToPath(new URL("../scripts/dev.js", import.meta.url))], {
    env: { ...process.env, PORT: String(server.address().port) },
    encoding: "utf8", timeout: 10000,
  });
  assert.equal(child.error, undefined);
  assert.equal(child.status, 1);
  assert.match(child.stderr, /is occupied/);
  assert.equal((await request("/__dev/health")).status, 200);
});

test("public pages and clean routes work; private files and foreign origins do not", async () => {
  for (const path of ["/", "/learn", "/map.html", "/seeds/", "/join?step=1", "/claims-engine"]) {
    const response = await request(path);
    assert.equal(response.status, 200, path);
    assert.match(await response.text(), /Local demo · synthetic data/);
  }
  for (const path of ["/.env.local", "/.git/config", "/package.json", "/api/_lib/notion.js", "/scripts/dev.js", "/missing"]) {
    assert.equal((await request(path)).status, 404, path);
  }
  const foreignHostStatus = await new Promise((resolve, reject) => {
    get(base, { headers: { Host: "example.test" } }, (response) => {
      response.resume();
      resolve(response.statusCode);
    }).on("error", reject);
  });
  assert.equal(foreignHostStatus, 403);
  assert.equal((await request("/api/seeds", { headers: { Origin: "https://example.test" } })).status, 403);
});

test("self-hosted font files retain their binary content and font MIME type", async () => {
  const path = "/assets/fonts/fraunces-latin.woff2";
  const response = await request(path);
  assert.equal(response.status, 200);
  assert.equal(response.headers.get("content-type"), "font/woff2");
  assert.deepEqual(Buffer.from(await response.arrayBuffer()), await readFile(new URL(`..${path}`, import.meta.url)));
});

test("the council dashboard loads directly and legacy admin links redirect without breaking assets", async () => {
  for (const path of ["/council", "/council/", "/council.html"]) {
    const response = await request(path);
    assert.equal(response.status, 200, path);
    const html = await response.text();
    assert.match(html, /action="\/council"/);
    assert.match(html, /Local demo · synthetic data · no email is sent/);
    assert.doesNotMatch(html, /id="demo-help" hidden/);
  }
  for (const path of ["/admin", "/admin/", "/admin.html"]) {
    const response = await request(`${path}?search=River`, { redirect: "manual" });
    assert.equal(response.status, 308, path);
    assert.equal(response.headers.get("location"), "/council?search=River");
  }
  for (const path of ["/admin/app.js", "/admin/style.css", "/admin/theme.js"]) {
    assert.equal((await request(path, { redirect: "manual" })).status, 200, path);
  }
});

test("actual read handlers exclude pending members and private fields, and resolve contributors", async () => {
  const response = await request("/api/members");
  assert.equal(response.headers.get("cache-control"), "no-store");
  const { members } = await response.json();
  assert.equal(members.length, 2);
  assert.ok(members.every((member) => member.status === "Active"));
  assert.doesNotMatch(JSON.stringify(members), /private-|pending@example|Email|Telegram/);
  const { contributions } = await (await request("/api/contributions")).json();
  assert.equal(contributions[0].contributors[0].name, "Demo Gardener");
});

test("unsupported methods, malformed JSON, and oversized bodies fail clearly", async () => {
  const method = await request("/api/apply");
  assert.equal(method.status, 405);
  assert.equal(method.headers.get("allow"), "POST");
  assert.equal((await request("/api/seeds", { method: "POST", body: "text" })).status, 415);
  assert.equal((await request("/api/seeds", {
    method: "POST", headers: { "Content-Type": "application/json" }, body: "{",
  })).status, 400);
  assert.equal((await post("/api/seeds", null)).status, 400);
  assert.equal((await post("/api/seeds", { text: "x".repeat(9000) })).status, 413);
});

test("seed validation and honeypot run in the actual handler; accepted seeds are readable", async () => {
  assert.equal((await post("/api/seeds", { text: "x" })).status, 400);
  assert.equal((await post("/api/seeds", { text: "x".repeat(241) })).status, 400);
  assert.equal((await post("/api/seeds", { text: "A synthetic new seed" })).status, 200);
  assert.equal((await post("/api/seeds", { text: "Bot seed", website_confirm: "spam" })).status, 200);
  const { seeds } = await (await request("/api/seeds")).json();
  assert.ok(seeds.some((seed) => seed.text === "A synthetic new seed"));
  assert.ok(!seeds.some((seed) => seed.text === "Bot seed"));
});

test("membership references open the matching sections on the public site", async () => {
  const join = await (await request("/join")).text();
  const docs = await (await request("/membership")).text();
  assert.doesNotMatch(join, /notion\.so|portal\.opencivics|value="organization"|name="telegram"/);
  const references = [...join.matchAll(/<a href="\/membership#([\w-]+)"[^>]*>/g)];
  assert.deepEqual(references.map(([, id]) => id).sort(), ["agreement", "capital", "onboarding", "protocol"]);
  for (const [anchor, id] of references) {
    assert.match(anchor, /target="_blank"/);
    assert.match(anchor, /rel="noopener"/);
    assert.ok(docs.includes(`id="${id}"`));
  }
});

test("application validation, pending publication gate, and rate limiting use actual handlers", async () => {
  assert.equal((await post("/api/apply", {})).status, 400);
  assert.equal((await post("/api/apply", { "full-name": "Demo", email: "invalid" })).status, 400);
  const body = { "full-name": "New Demo Applicant", email: "new@example.test" };
  assert.deepEqual(await (await post("/api/apply", body)).json(), { ok: true });
  const { members } = await (await request("/api/members")).json();
  assert.ok(!members.some((member) => member.name === body["full-name"]));
  assert.equal((await post("/api/apply", body)).status, 200);
  assert.equal((await post("/api/apply", body)).status, 200);
  assert.equal((await post("/api/apply", body)).status, 429);
});

test("local scenarios distinguish empty/error data and allow recovery without live calls", async () => {
  const scenario = (name) => request(`/__dev/scenario?name=${name}`, { method: "POST" });
  try {
    await scenario("empty");
    assert.deepEqual(await (await request("/api/members")).json(), { members: [] });
    assert.deepEqual(await (await request("/api/contributions")).json(), { contributions: [] });
    await scenario("error-once");
    assert.equal((await request("/api/members")).status, 503);
    assert.equal((await request("/api/members")).status, 200);
    assert.equal((await request("/api/contributions")).status, 503);
    assert.equal((await request("/api/contributions")).status, 200);
    await scenario("rate-limit-once");
    assert.equal((await post("/api/seeds", { text: "An artificial rejection" })).status, 429);
    await scenario("offline");
    await assert.rejects(request("/api/members"), TypeError);
    await assert.rejects(post("/api/seeds", { text: "An unconfirmed draft" }), TypeError);
    assert.equal((await scenario("not-a-scenario")).status, 400);
  } finally {
    await scenario("normal");
  }
  assert.equal((await request("/api/members")).status, 200);
});

test("static text supports gzip without changing the document or font bytes", async () => {
  const plain = await request("/style.css", { headers: { "Accept-Encoding": "identity" } });
  assert.equal(plain.headers.get("content-encoding"), null);
  const compressed = await request("/style.css", { headers: { "Accept-Encoding": "gzip" } });
  assert.equal(compressed.headers.get("content-encoding"), "gzip");
  assert.equal(compressed.headers.get("vary"), "Accept-Encoding");
  assert.equal(await compressed.text(), await plain.text());
  const declined = await request("/style.css", { headers: { "Accept-Encoding": "gzip;q=0" } });
  assert.equal(declined.headers.get("content-encoding"), null);
  const weighted = await request("/style.css", { headers: { "Accept-Encoding": "br, gzip;q=0.5" } });
  assert.equal(weighted.headers.get("content-encoding"), "gzip");
  assert.equal((await request("/assets/fonts/fraunces-latin.woff2")).headers.get("content-encoding"), null);
});
