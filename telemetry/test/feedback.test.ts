import { createHmac, randomUUID } from "node:crypto";
import { readFileSync } from "node:fs";
import { afterAll, beforeAll, beforeEach, expect, it } from "vitest";
import { start } from "./runtime";

const url = "https://telemetry.test/v1/feedback";
const key = randomUUID();
const id = "6a57294d-9367-4a79-93f5-5bdb87519a7b";
const tag = (uuid: string) => createHmac("sha256", key).update(uuid.toLowerCase()).digest("hex");
let mf: Awaited<ReturnType<typeof start>>;
let db: Awaited<ReturnType<typeof mf.getD1Database>>;
let bucket: Awaited<ReturnType<typeof mf.getR2Bucket>>;
let usage: Awaited<ReturnType<typeof mf.unsafeGetDurableObjectStorage>>;

const png = (size = 64) => {
  const bytes = new Uint8Array(size);
  bytes.set([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
  return Buffer.from(bytes).toString("base64");
};
const jpeg = () => Buffer.from([0xff, 0xd8, 0xff, 0xe0, 0, 0, 0, 0]).toString("base64");

const valid = () => ({
  schemaVersion: 1,
  installId: id,
  text: "The loop handles feel late.\nSecond line.",
  screenshot: { type: "image/png", data: png() },
  metadata: {
    appVersion: "0.1.0", build: "42", osVersion: "26.1", hardwareModel: "Mac16,1",
    screen: "song", song: { seconds: 215, bpm: 120.5, key: "A minor" },
  },
});

beforeAll(async () => {
  mf = await start(randomUUID(), key);
  db = await mf.getD1Database("DB");
  bucket = await mf.getR2Bucket("SCREENSHOTS");
  const sql = ["0001_batches.sql", "0002_feedback.sql"].map(f => readFileSync(`migrations/${f}`, "utf8")).join("\n");
  await db.batch(sql.split(";").filter(s => s.trim()).map(s => db.prepare(s)));
  expect((await post(valid())).status).toBe(204);
  usage = await mf.unsafeGetDurableObjectStorage("shedcraft-telemetry", "DailyQuota", { name: "global" });
});
afterAll(async () => mf?.dispose());
beforeEach(async () => {
  await db.prepare("DELETE FROM feedback").run();
  const { objects } = await bucket.list();
  await bucket.delete(objects.map(o => o.key));
  await usage.exec("UPDATE feedback_usage SET day = unixepoch() / 86400, items = 0, bytes = 0");
});

function send(body: string, headers = {}) {
  return mf.dispatchFetch(url, {
    method: "POST", headers: { "Content-Type": "application/json", ...headers }, body,
  });
}
const post = (value: unknown) => send(JSON.stringify(value));
const rows = async () => (await db.prepare("SELECT * FROM feedback").all()).results;

it("stores the text, metadata and a screenshot object, with a keyed install tag", async () => {
  const res = await send(JSON.stringify(valid()), { "User-Agent": "private", "X-Forwarded-For": "192.0.2.7" });
  expect(res.status).toBe(204);
  const [row] = await rows();
  expect(row).toEqual({
    install_id: tag(id), received_at: expect.any(Number), schema_version: 1,
    message: "The loop handles feel late.\nSecond line.",
    app_version: "0.1.0", build: "42", os_version: "26.1", hardware_model: "Mac16,1", screen: "song",
    song_open: 1, song_seconds: 215, song_bpm: 120.5, song_key: "A minor",
    screenshot_key: expect.stringMatching(/^feedback\/[0-9a-f-]{36}\.png$/), screenshot_type: "image/png",
  });
  const object = await bucket.get(row!.screenshot_key as string);
  expect(object?.httpMetadata?.contentType).toBe("image/png");
  expect((await object!.arrayBuffer()).byteLength).toBe(64);
  expect(JSON.stringify(row)).not.toContain("192.0.2.7");
});

it("accepts feedback without a screenshot or a song", async () => {
  const body = { ...valid(), screenshot: null, metadata: { ...valid().metadata, screen: "home", song: null } };
  expect((await post(body)).status).toBe(204);
  expect(await rows()).toEqual([expect.objectContaining({
    song_open: 0, song_seconds: null, song_bpm: null, song_key: null, screenshot_key: null, screenshot_type: null,
  })]);
  expect((await bucket.list()).objects).toHaveLength(0);
});

it("accepts a JPEG and stores the extension", async () => {
  expect((await post({ ...valid(), screenshot: { type: "image/jpeg", data: jpeg() } })).status).toBe(204);
  expect((await rows())[0]!.screenshot_key).toMatch(/\.jpg$/);
});

it("trims the text and enforces its length", async () => {
  expect((await post({ ...valid(), text: "  hi  " })).status).toBe(204);
  expect((await rows())[0]!.message).toBe("hi");
  expect((await post({ ...valid(), text: "a".repeat(5_000) })).status).toBe(204);
  for (const text of ["", "   \n", "a".repeat(5_001), "bell\u0007", 5]) {
    expect((await post({ ...valid(), text })).status, JSON.stringify(text)).toBe(400);
  }
});

it("rejects unknown keys, wrong types and bad metadata", async () => {
  const v = valid();
  const bad: unknown[] = [
    { ...v, extra: 1 },
    { ...v, schemaVersion: 2 },
    { ...v, installId: "not-a-uuid" },
    { ...v, metadata: { ...v.metadata, fileName: "song.wav" } },
    { ...v, metadata: { ...v.metadata, song: { ...v.metadata.song, name: "x" } } },
    { ...v, metadata: { ...v.metadata, screen: "settings" } },
    { ...v, metadata: { ...v.metadata, hardwareModel: "/Users/tanner" } },
    { ...v, metadata: { ...v.metadata, song: { ...v.metadata.song, key: "/Users/a/b.wav" } } },
    { ...v, metadata: { ...v.metadata, song: { ...v.metadata.song, bpm: 9000 } } },
    { ...v, screenshot: { type: "image/gif", data: png() } },
    { ...v, screenshot: { type: "image/png", data: png(), name: "a.png" } },
  ];
  for (const body of bad) expect((await post(body)).status, JSON.stringify(body).slice(0, 80)).toBe(400);
  expect(await rows()).toEqual([]);
});

it("accepts a virtual Mac model", async () => {
  const v = valid();
  expect((await post({ ...v, metadata: { ...v.metadata, hardwareModel: "VirtualMac2,1" } })).status).toBe(204);
});

it("checks the screenshot bytes against the declared type and size", async () => {
  expect((await post({ ...valid(), screenshot: { type: "image/png", data: jpeg() } })).status).toBe(400);
  expect((await post({ ...valid(), screenshot: { type: "image/jpeg", data: png() } })).status).toBe(400);
  expect((await post({ ...valid(), screenshot: { type: "image/png", data: "!!!!" } })).status).toBe(400);
  expect((await post({ ...valid(), screenshot: { type: "image/png", data: "" } })).status).toBe(400);
  expect((await post({ ...valid(), screenshot: { type: "image/png", data: png(2 * 1024 * 1024) } })).status).toBe(204);
  expect((await post({ ...valid(), screenshot: { type: "image/png", data: png(2 * 1024 * 1024 + 3) } })).status).toBe(400);
  expect((await rows()).length).toBe(1);
});

it("limits the request body even without a Content-Length", async () => {
  const huge = JSON.stringify({ ...valid(), text: "a".repeat(4 * 1024 * 1024) });
  expect((await send(huge)).status).toBe(413);
  const stream = new ReadableStream({
    start(controller) { controller.enqueue(new TextEncoder().encode(huge)); controller.close(); },
  });
  const res = await mf.dispatchFetch(url, {
    method: "POST", headers: { "Content-Type": "application/json" }, body: stream, duplex: "half",
  } as unknown as Parameters<typeof mf.dispatchFetch>[1]);
  expect(res.status).toBe(413);
});

it("requires JSON and POST", async () => {
  expect((await send(JSON.stringify(valid()), { "Content-Type": "text/plain" })).status).toBe(415);
  expect((await mf.dispatchFetch(url)).status).toBe(404);
  expect((await send("{")).status).toBe(400);
});

it("allows five per install each hour, then removes the extra screenshot", async () => {
  for (let i = 0; i < 5; i++) expect((await post(valid())).status).toBe(204);
  expect((await post(valid())).status).toBe(429);
  expect((await rows()).length).toBe(5);
  expect((await bucket.list()).objects).toHaveLength(5);
  expect((await post({ ...valid(), installId: randomUUID() })).status).toBe(204);
});

it("stops at the shared daily allowance without touching storage", async () => {
  await usage.exec("UPDATE feedback_usage SET items = 200");
  expect((await post(valid())).status).toBe(429);
  await usage.exec("UPDATE feedback_usage SET items = 0, bytes = 100 * 1024 * 1024");
  expect((await post(valid())).status).toBe(429);
  expect(await rows()).toEqual([]);
  expect((await bucket.list()).objects).toHaveLength(0);
});

it("erases an install's feedback and screenshots", async () => {
  expect((await post(valid())).status).toBe(204);
  const res = await mf.dispatchFetch(`https://telemetry.test/v1/installs/${id}`, { method: "DELETE" });
  expect(res.status).toBe(204);
  expect(await rows()).toEqual([]);
  expect((await bucket.list()).objects).toHaveLength(0);
});
