import { createHmac, randomUUID } from "node:crypto";
import { readFileSync } from "node:fs";
import { ReadableStream } from "node:stream/web";
import { afterAll, beforeAll, beforeEach, expect, it } from "vitest";
import { start } from "./runtime";

const base = "https://telemetry.test/v1";
const token = randomUUID();
const key = randomUUID();
const tag = (uuid: string) => createHmac("sha256", key).update(uuid.toLowerCase()).digest("hex");
const example = JSON.parse(readFileSync("../docs/telemetry.md", "utf8").split("```json")[1]!.split("```")[0]!);
const id = example.installId;
let mf: Awaited<ReturnType<typeof start>>;
let usage: Awaited<ReturnType<typeof mf.unsafeGetDurableObjectStorage>>;
let db: Awaited<ReturnType<typeof mf.getD1Database>>;

beforeAll(async () => {
  mf = await start(token, key);
  db = await mf.getD1Database("DB");
  await migrate(db);
  // Initialize the object's schema before inspecting or seeding its storage.
  expect((await post()).status).toBe(204);
  usage = await mf.unsafeGetDurableObjectStorage("shedcraft-telemetry", "DailyQuota", { name: "global" });
});

async function migrate(database: typeof db) {
  const sql = ["0001_batches.sql", "0002_feedback.sql"].map(f => readFileSync(`migrations/${f}`, "utf8")).join("\n");
  await database.batch(sql.split(";").filter(s => s.trim()).map(s => database.prepare(s)));
}
afterAll(async () => mf?.dispose());
beforeEach(async () => {
  await db.prepare("DELETE FROM batches").run();
  await usage.exec("UPDATE usage SET day = unixepoch() / 86400, batches = 0, bytes = 0, deletes = 0");
});

function send(body: string, headers = {}) {
  return mf.dispatchFetch(`${base}/events`, {
    method: "POST", headers: { "Content-Type": "application/json", ...headers }, body,
  });
}

function post(overrides = {}) {
  return send(JSON.stringify({ ...example, ...overrides }));
}

function remove(install: string) {
  return mf.dispatchFetch(`${base}/installs/${install}`, { method: "DELETE" });
}

function summary(authorization = `Bearer ${token}`) {
  return mf.dispatchFetch(`${base}/summary`, { headers: { Authorization: authorization } });
}

async function rows() {
  return (await db.prepare("SELECT * FROM batches").all()).results;
}

it("reports health", async () => {
  expect(await (await mf.dispatchFetch(`${base}/health`)).json()).toEqual({ ok: true });
});

it("stores only the validated example and receipt time, excluding transport metadata", async () => {
  const res = await send(JSON.stringify(example), {
    "User-Agent": "private-agent", "X-Forwarded-For": "192.0.2.7", "X-Test": "private",
  });
  expect(res.status).toBe(204);
  expect(await rows()).toEqual([{
    install_id: tag(id),
    received_at: expect.any(Number),
    schema_version: 1,
    app_version: example.appVersion,
    os_version: example.osVersion,
    hardware_model: example.hardwareModel,
    events: JSON.stringify(example.events),
  }]);
});

it("stores only a keyed tag even when the UUID is an external identifier", async () => {
  const recording = "b1a9c0e9-d987-4042-ae91-78d6a3267d69";
  expect((await post({ installId: recording.toUpperCase() })).status).toBe(204);
  const stored = await rows();
  expect(JSON.stringify(stored)).not.toContain(recording);
  expect(stored[0]?.install_id).toBe(tag(recording));
  expect((await remove(recording)).status).toBe(204);
  expect(await rows()).toHaveLength(0);
});

it.each([undefined, "", token])("fails closed without a dedicated HMAC key %#", async badKey => {
  const unconfigured = await start(token, badKey);
  try {
    const database = await unconfigured.getD1Database("DB");
    await migrate(database);
    const response = await unconfigured.dispatchFetch(`${base}/events`, {
      method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(example),
    });
    expect(response.status).toBe(503);
    expect((await database.prepare("SELECT * FROM batches").all()).results).toHaveLength(0);
    expect((await unconfigured.dispatchFetch(`${base}/installs/${id}`, { method: "DELETE" })).status).toBe(503);
  } finally {
    await unconfigured.dispose();
  }
});

it.each([
  { extra: true },
  { ["__proto__"]: { title: "private" } },
  { email: "person@example.test" },
  { schemaVersion: 2 },
  { installId: "person@example.test" },
  { appVersion: "1.0.0" },
  { osVersion: "15.0-private" },
  { hardwareModel: "My MacBook" },
  { events: [] },
  { events: Array(30000).fill(0) },
  { events: [{ name: "installed_models", models: Array(30000).fill(0) }] },
  { events: Array(51).fill(example.events[0]) },
  { events: [{ name: "song_open" }] },
  { events: [{ name: "hang", maxDurationMs: 10, count: 1, stackTrace: "private" }] },
  { events: [{ name: "crash", kind: "other", count: 1, fileName: "private" }] },
  { events: [{ name: "timing", operation: "open", durationMs: -1 }] },
  { events: [{ name: "stretch_engine", engine: "/Users/private" }] },
  { events: [{ name: "installed_models", models: ["secret"] }] },
  { events: [{ name: "installed_models", models: ["btc", "btc"] }] },
  { events: [{ name: "feature_use", feature: "loop", count: 1.5 }] },
  { events: [example.events[0], { name: "audio_overload", count: 1, path: "/private" }] },
])("rejects invalid batch %# in full", async overrides => {
  expect((await post(overrides)).status).toBe(400);
  expect(await rows()).toHaveLength(0);
});

it("caps total occurrences including events without a count", async () => {
  const counted = { name: "audio_overload", count: 999 };
  const single = { name: "installed_models", models: [] };
  expect((await post({ events: [counted, single] })).status).toBe(204);
  expect((await post({ events: [counted, single, single] })).status).toBe(400);
  expect((await post({ events: Array(50).fill({ ...counted, count: 1_000_000 }) })).status).toBe(400);
  expect(await rows()).toHaveLength(1);
});

it("rejects malformed JSON and non-JSON media types", async () => {
  expect((await send("{")).status).toBe(400);
  expect((await send("{}", { "Content-Type": "text/plain" })).status).toBe(415);
});

it("accepts 50 events and 65536 bytes but rejects one extra byte", async () => {
  const body = JSON.stringify({ ...example, events: Array(50).fill(example.events[0]) }).padEnd(65_536);
  expect((await send(body)).status).toBe(204);
  expect((await send(body + " ")).status).toBe(413);
  expect(await rows()).toHaveLength(1);
});

it("enforces the byte cap across chunks without a declared length", async () => {
  const body = new ReadableStream<Uint8Array>({
    start(controller) {
      controller.enqueue(new TextEncoder().encode(JSON.stringify(example).padEnd(65_536)));
      controller.enqueue(new Uint8Array([32]));
      controller.close();
    },
  });
  const response = await mf.dispatchFetch(`${base}/events`, {
    method: "POST", headers: { "Content-Type": "application/json" }, body, duplex: "half",
  });
  expect(response.status).toBe(413);
  expect(await rows()).toHaveLength(0);
});

it("limits concurrent batches by canonical UUID and releases expired slots", async () => {
  const responses = await Promise.all([post(), post(), post(), post({ installId: id.toUpperCase() })]);
  expect(responses.map(r => r.status).sort()).toEqual([204, 204, 204, 429]);
  expect((await post({ installId: randomUUID() })).status).toBe(204);
  expect(await rows()).toHaveLength(4);
  await db.prepare("UPDATE batches SET received_at = unixepoch() - 301").run();
  expect((await post()).status).toBe(204);
});

it("admits only the final daily slot across UUIDs, deletion and object eviction", async () => {
  await usage.exec("UPDATE usage SET batches = 2999");
  const ids = Array.from({ length: 8 }, () => randomUUID());
  const results = await Promise.all(ids.map(installId => post({ installId })));
  expect(results.map(r => r.status).sort()).toEqual([204, ...Array(7).fill(429)]);
  expect(await rows()).toHaveLength(1);
  expect((await remove(ids[results.findIndex(r => r.status === 204)]!)).status).toBe(204);
  expect(await rows()).toHaveLength(0);
  await mf.unsafeEvictDurableObject("shedcraft-telemetry", "DailyQuota", { name: "global" });
  expect((await post({ installId: randomUUID() })).status).toBe(429);
  expect(await rows()).toHaveLength(0);
});

it("charges the stored fields and both integers, rejecting one byte over and concurrent overflow", async () => {
  const size = 16 + Buffer.byteLength(tag(id) + example.appVersion + example.osVersion +
    example.hardwareModel + JSON.stringify(example.events));
  await usage.exec("UPDATE usage SET bytes = ?", 2_097_152 - size);
  expect((await post({ appVersion: example.appVersion + "0" })).status).toBe(429);
  const ids = [id, randomUUID()];
  const results = await Promise.all(ids.map(installId => post({ installId })));
  expect(results.map(r => r.status).sort()).toEqual([204, 429]);
  expect(await usage.exec("SELECT batches, bytes FROM usage")).toEqual([{ batches: 1, bytes: 2_097_152 }]);
  expect(await rows()).toHaveLength(1);
  expect((await remove(ids[results.findIndex(r => r.status === 204)]!)).status).toBe(204);
  expect(await rows()).toHaveLength(0);
  expect((await post({ installId: randomUUID() })).status).toBe(429);
  expect(await rows()).toHaveLength(0);
});

it("budgets DELETE separately, including misses, and resets both budgets on the next UTC day", async () => {
  await usage.exec("UPDATE usage SET deletes = 999");
  expect((await remove(randomUUID())).status).toBe(204);
  expect((await post()).status).toBe(204);
  expect((await remove(id)).status).toBe(429);
  expect(await rows()).toHaveLength(1);
  await usage.exec("UPDATE usage SET day = day - 1, batches = 3000, bytes = 2097152");
  expect((await remove(id)).status).toBe(204);
  expect((await post()).status).toBe(204);
  expect(await usage.exec("SELECT batches, deletes FROM usage")).toEqual([{ batches: 1, deletes: 1 }]);
});

it("returns empty 503s and leaves D1 untouched when quota storage fails", async () => {
  await post();
  const before = await rows();
  await usage.exec("CREATE TRIGGER unavailable BEFORE UPDATE ON usage BEGIN SELECT RAISE(ABORT, 'private'); END");
  try {
    for (const res of [await post({ installId: randomUUID() }), await remove(id)]) {
      expect(res.status).toBe(503);
      expect(await res.text()).toBe("");
    }
    expect(await rows()).toEqual(before);
  } finally {
    await usage.exec("DROP TRIGGER unavailable");
  }
});

it("deletes all and only the selected install, idempotently", async () => {
  const other = randomUUID();
  await post();
  await post();
  await post({ installId: other });
  expect(await rows()).toHaveLength(3);
  expect((await remove("invalid")).status).toBe(400);
  expect((await remove(id.toUpperCase())).status).toBe(204);
  expect((await remove(id)).status).toBe(204);
  expect(await rows()).toEqual([expect.objectContaining({ install_id: tag(other) })]);
});

it("cron removes only batches strictly older than 90 days", async () => {
  const scheduledTime = new Date("2026-12-07T03:17:00Z");
  const cutoff = scheduledTime.getTime() / 1000 - 90 * 86400;
  const other = randomUUID();
  await post();
  await post({ installId: other });
  await db.prepare("UPDATE batches SET received_at = ?1 - (install_id = ?2)").bind(cutoff, tag(other)).run();
  expect(await rows()).toHaveLength(2);
  await (await mf.getWorker()).scheduled({ scheduledTime, cron: "17 3 * * *" });
  expect(await rows()).toEqual([expect.objectContaining({ received_at: cutoff })]);
});

it("bounds cron work on a backlog and resumes on the next run", async () => {
  await db.prepare(`
    WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i + 1 FROM n WHERE i < 10001)
    INSERT INTO batches SELECT ?1, 0, 1, '0.1', '15.1', 'Mac16,1', '[]' FROM n
  `).bind(tag(id)).run();
  const worker = await mf.getWorker();
  await worker.scheduled({ scheduledTime: new Date(), cron: "17 3 * * *" });
  expect(await rows()).toHaveLength(1);
  await worker.scheduled({ scheduledTime: new Date(), cron: "17 3 * * *" });
  expect(await rows()).toHaveLength(0);
});

it("requires a configured secret and the correct bearer token", async () => {
  expect((await mf.dispatchFetch(`${base}/summary`)).status).toBe(401);
  expect((await summary("Bearer wrong")).status).toBe(401);
  expect((await summary(`Basic ${token}`)).status).toBe(401);
  const unconfigured = await start();
  try {
    const res = await unconfigured.dispatchFetch(`${base}/summary`, {
      headers: { Authorization: "Bearer undefined" },
    });
    expect(res.status).toBe(401);
  } finally {
    await unconfigured.dispose();
  }
});

it("returns aggregate occurrences only, without changing stored data", async () => {
  const event = { name: "audio_overload", count: 3 };
  await post({ events: [event, { name: "timing", operation: "analysis", durationMs: 50 }] });
  await post({ installId: randomUUID(), events: [event] });
  const before = await rows();
  const res = await summary();
  expect(res.status).toBe(200);
  expect(res.headers.get("Cache-Control")).toBe("no-store");
  expect(await res.json()).toEqual({ counts: [
    { name: "audio_overload", count: 6 }, { name: "timing", count: 1 },
  ] });
  expect(await rows()).toEqual(before);
});
