import { createClient } from "@supabase/supabase-js";
import { resendMessageId } from "./_lib/notification-result.js";

export async function dispatch(rpc, env, request) {
  const job = await rpc(null, null);
  if (!job) return;
  const response = await request("https://api.resend.com/emails/batch", {
    method: "POST",
    signal: AbortSignal.timeout(10000),
    headers: {
      Authorization: `Bearer ${env.RESEND_API_KEY}`,
      "Content-Type": "application/json",
      "Idempotency-Key": `council-${job.key}`,
    },
    body: JSON.stringify(
      job.addresses.map((address) => ({
        from: `Regen Commons <${env.RESEND_FROM_EMAIL}>`,
        reply_to: env.RESEND_REPLY_TO_EMAIL || "regencommons@proton.me",
        to: [address],
        subject: job.subject,
        text: job.body + "\n\nTo stop receiving council invitations, reply with “unsubscribe”.",
      }))
    ),
  });
  if (!response.ok) throw new Error("mail_rejected");
  const ids = (await response.json()).data.map((item) => item.id);
  if (
    ids.length !== job.addresses.length ||
    !ids.every(resendMessageId) ||
    new Set(ids).size !== ids.length
  )
    throw new Error("invalid_receipt");
  await rpc(job.lease, ids);
}

export default async function handler(req, res) {
  res.setHeader("Cache-Control", "private, no-store");
  const env = process.env;
  if (
    req.method !== "POST" ||
    !env.COUNCIL_CRON_SECRET ||
    req.headers.authorization !== `Bearer ${env.COUNCIL_CRON_SECRET}`
  )
    return res.status(403).json({ error: "forbidden" });
  try {
    if (!env.RESEND_FROM_EMAIL || !env.RESEND_API_KEY || !env.SUPABASE_INTAKE_SECRET)
      throw new Error("mail_offline");
    const db = createClient(env.SUPABASE_URL, env.SUPABASE_PUBLISHABLE_KEY, {
      auth: { persistSession: false, autoRefreshToken: false },
      global: {
        fetch: (url, options) => fetch(url, { ...options, signal: AbortSignal.timeout(8000) }),
      },
    });
    await dispatch(
      async (lease, ids) => {
        const { data, error } = await db.rpc("council_dispatch", {
          p_secret: env.SUPABASE_INTAKE_SECRET,
          p_lease: lease,
          p_ids: ids,
        });
        if (error) throw new Error("dispatch_failed");
        return data;
      },
      env,
      fetch
    );
    return res.status(200).json({ ok: true });
  } catch {
    return res.status(503).json({ error: "dispatch_unavailable" });
  }
}
