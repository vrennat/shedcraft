import { maxFeedbackBody, parseFeedback, type Feedback } from "./feedback";
import { batch, installId, type Batch } from "./schema";

export { DailyQuota } from "./quota";

const maxBytes = 65_536;
const windowSeconds = 300;
const batchLimit = 3;
const retentionSeconds = 90 * 86_400;
const feedbackWindowSeconds = 3_600;
const feedbackLimit = 5;

function empty(status: number) {
  return new Response(null, { status });
}

async function readJson<T>(
  request: Request, limit: number, parse: (value: unknown) => T | null,
): Promise<T | Response> {
  if (Number(request.headers.get("Content-Length")) > limit) return empty(413);
  if (request.headers.get("Content-Type")?.split(";")[0]?.trim().toLowerCase() !== "application/json") {
    return empty(415);
  }
  if (!request.body) return empty(400);

  // Enforce the byte limit even for streams with no Content-Length.
  const reader = request.body.getReader();
  const buffer = new Uint8Array(limit);
  let length = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      if (length + value.byteLength > limit) {
        await reader.cancel();
        return empty(413);
      }
      buffer.set(value, length);
      length += value.byteLength;
    }
    const text = new TextDecoder("utf-8", { fatal: true, ignoreBOM: false }).decode(buffer.subarray(0, length));
    return parse(JSON.parse(text)) ?? empty(400);
  } catch {
    return empty(400);
  }
}

async function installTag(uuid: string, env: Env): Promise<string> {
  const secret = env.INSTALL_HMAC_KEY;
  if (!secret || secret.trim().length < 32 || secret === env.SUMMARY_TOKEN) {
    throw new Error("Invalid install key configuration");
  }
  const encoder = new TextEncoder();
  const key = await crypto.subtle.importKey(
    "raw", encoder.encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"],
  );
  const digest = await crypto.subtle.sign("HMAC", key, encoder.encode(uuid));
  return Array.from(new Uint8Array(digest), byte => byte.toString(16).padStart(2, "0")).join("");
}

async function ingest(request: Request, env: Env): Promise<Response> {
  const data = await readJson<Batch>(request, maxBytes, value => {
    const parsed = batch.safeParse(value);
    return parsed.success ? parsed.data : null;
  });
  if (data instanceof Response) return data;

  const tag = await installTag(data.installId, env);
  const events = JSON.stringify(data.events);
  // Charge exactly the UTF-8 text bound below and 8 bytes per integer.
  const bytes = 16 + new TextEncoder().encode(
    tag + data.appVersion + data.osVersion + data.hardwareModel + events,
  ).byteLength;
  const day = await env.QUOTA.getByName("global").reserve(bytes);
  if (day === null) return empty(429);

  // Reject stale reservations across UTC midnight. Keep the rolling check
  // and insert atomic, including concurrent requests for the same install.
  const result = await env.DB.prepare(`
    INSERT INTO batches (install_id, received_at, schema_version, app_version, os_version, hardware_model, events)
    SELECT ?1, unixepoch(), ?2, ?3, ?4, ?5, ?6
    WHERE unixepoch() / 86400 = ?9
      AND (SELECT count(*) FROM batches WHERE install_id = ?1 AND received_at > unixepoch() - ?7) < ?8
  `).bind(
    tag, data.schemaVersion, data.appVersion, data.osVersion, data.hardwareModel,
    events, windowSeconds, batchLimit, day,
  ).run();
  return result.meta.changes === 1 ? empty(204) : empty(429);
}

async function submitFeedback(request: Request, env: Env): Promise<Response> {
  const data = await readJson<Feedback>(request, maxFeedbackBody, parseFeedback);
  if (data instanceof Response) return data;

  const tag = await installTag(data.installId, env);
  const image = data.screenshot;
  const bytes = 16 + new TextEncoder().encode(tag + data.text + JSON.stringify(data.metadata)).byteLength
    + (image?.bytes.byteLength ?? 0);
  const day = await env.QUOTA.getByName("global").reserveFeedback(bytes);
  if (day === null) return empty(429);

  const key = image ? `feedback/${crypto.randomUUID()}.${image.type === "image/png" ? "png" : "jpg"}` : null;
  if (image && key) await env.SCREENSHOTS.put(key, image.bytes, { httpMetadata: { contentType: image.type } });

  const m = data.metadata;
  const result = await env.DB.prepare(`
    INSERT INTO feedback (install_id, received_at, schema_version, message, app_version, build, os_version,
      hardware_model, screen, song_open, song_seconds, song_bpm, song_key, screenshot_key, screenshot_type)
    SELECT ?1, unixepoch(), ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14
    WHERE unixepoch() / 86400 = ?17
      AND (SELECT count(*) FROM feedback WHERE install_id = ?1 AND received_at > unixepoch() - ?15) < ?16
  `).bind(
    tag, 1, data.text, m.appVersion, m.build, m.osVersion, m.hardwareModel, m.screen,
    m.song ? 1 : 0, m.song?.seconds ?? null, m.song?.bpm ?? null, m.song?.key ?? null,
    key, image?.type ?? null, feedbackWindowSeconds, feedbackLimit, day,
  ).run();
  if (result.meta.changes === 1) return empty(204);
  if (key) await env.SCREENSHOTS.delete(key);
  return empty(429);
}

async function summary(request: Request, env: Env): Promise<Response> {
  const authorization = request.headers.get("Authorization");
  if (!env.SUMMARY_TOKEN || !authorization) return empty(401);

  const digest = (value: string) => crypto.subtle.digest("SHA-256", new TextEncoder().encode(value));
  const [provided, expected] = await Promise.all([
    digest(authorization), digest(`Bearer ${env.SUMMARY_TOKEN}`),
  ]);
  if (!crypto.subtle.timingSafeEqual(provided, expected)) return empty(401);

  const { results } = await env.DB.prepare(`
    SELECT json_extract(e.value, '$.name') AS name,
           sum(coalesce(json_extract(e.value, '$.count'), 1)) AS count
    FROM batches, json_each(batches.events) AS e
    WHERE received_at >= unixepoch() - ?1
    GROUP BY name ORDER BY name
  `).bind(retentionSeconds).all();
  return Response.json({ counts: results }, { headers: { "Cache-Control": "no-store" } });
}

export default {
  async fetch(request, env) {
    const path = new URL(request.url).pathname;
    try {
      if (request.method === "GET" && path === "/v1/health") return Response.json({ ok: true });
      if (request.method === "GET" && path === "/v1/summary") return await summary(request, env);
      if (request.method === "POST" && path === "/v1/events") return await ingest(request, env);
      if (request.method === "POST" && path === "/v1/feedback") return await submitFeedback(request, env);
      if (request.method === "DELETE" && path.startsWith("/v1/installs/")) {
        const id = installId.safeParse(path.slice("/v1/installs/".length));
        if (!id.success) return empty(400);
        const tag = await installTag(id.data, env);
        if (await env.QUOTA.getByName("global").reserve(null) === null) return empty(429);
        const { results } = await env.DB.prepare(
          "SELECT screenshot_key FROM feedback WHERE install_id = ?1 AND screenshot_key IS NOT NULL",
        ).bind(tag).all<{ screenshot_key: string }>();
        if (results.length > 0) await env.SCREENSHOTS.delete(results.map(r => r.screenshot_key));
        await env.DB.batch([
          env.DB.prepare("DELETE FROM batches WHERE install_id = ?1").bind(tag),
          env.DB.prepare("DELETE FROM feedback WHERE install_id = ?1").bind(tag),
        ]);
        return empty(204);
      }
      return empty(404);
    } catch {
      // Do not log or echo request details, credentials, or database errors.
      return empty(503);
    }
  },

  async scheduled(controller, env) {
    const cutoff = Math.floor(controller.scheduledTime / 1000) - retentionSeconds;
    const chunkSize = 500;
    const prune = env.DB.prepare(`
      DELETE FROM batches WHERE rowid IN (
        SELECT rowid FROM batches WHERE received_at < ?1 ORDER BY received_at LIMIT ?2
      )
    `).bind(cutoff, chunkSize);
    // More than three full days of admissions per run, with bounded D1 work.
    for (let chunk = 0; chunk < 20; chunk++) {
      if ((await prune.run()).meta.changes < chunkSize) break;
    }
    // Screenshots go first, so a failed run leaves rows that still point at them.
    for (let chunk = 0; chunk < 20; chunk++) {
      const { results } = await env.DB.prepare(`
        SELECT rowid, screenshot_key FROM feedback WHERE received_at < ?1 ORDER BY received_at LIMIT ?2
      `).bind(cutoff, chunkSize).all<{ rowid: number; screenshot_key: string | null }>();
      if (results.length === 0) break;
      const keys = results.flatMap(r => (r.screenshot_key ? [r.screenshot_key] : []));
      if (keys.length > 0) await env.SCREENSHOTS.delete(keys);
      await env.DB.batch(results.map(r => env.DB.prepare("DELETE FROM feedback WHERE rowid = ?1").bind(r.rowid)));
      if (results.length < chunkSize) break;
    }
  },
} satisfies ExportedHandler<Env>;
