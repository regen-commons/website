import assert from "node:assert/strict";
import test from "node:test";
import { dispatch } from "../api/council-dispatch.js";

test("send separate envelopes, preserve the batch key on ambiguous responses", async () => {
  const job = {
    addresses: ["a@example.test", "b@example.test"],
    lease: "fixture",
    key: "same-1",
    subject: "Council",
    body: "Hello",
  };
  const receipts = [];
  const rpc = async (lease, ids) => (lease ? receipts.push([lease, ids]) : job);
  const env = { RESEND_FROM_EMAIL: "test@example.test", RESEND_API_KEY: "synthetic" };
  let attempts = 0;
  const ids = job.addresses.map(() => crypto.randomUUID());
  const request = async (url, options) => {
    assert.equal(url, "https://api.resend.com/emails/batch");
    assert.equal(options.headers["Idempotency-Key"], "council-same-1");
    const payload = JSON.parse(options.body);
    assert.deepEqual(
      payload.map((item) => item.to),
      job.addresses.map((address) => [address])
    );
    attempts++;
    if (attempts === 1) throw new Error("timeout");
    return Response.json({ data: ids.slice(0, attempts - 1).map((id) => ({ id })) });
  };
  await assert.rejects(dispatch(rpc, env, request), /timeout/);
  await assert.rejects(dispatch(rpc, env, request), /invalid_receipt/);
  assert.equal(receipts.length, 0);
  await dispatch(rpc, env, request);
  assert.deepEqual(receipts, [["fixture", ids]]);
});
