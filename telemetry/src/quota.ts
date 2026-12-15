import { DurableObject } from "cloudflare:workers";

const dailyBatches = 3_000;
const dailyBytes = 2 * 1024 * 1024;
const dailyDeletes = 1_000;
const dailyFeedback = 200;
const dailyFeedbackBytes = 100 * 1024 * 1024;

// One global object. Keep only aggregate counters, even after an install is erased.
export class DailyQuota extends DurableObject<Env> {
  constructor(ctx: DurableObjectState, env: Env) {
    super(ctx, env);
    ctx.storage.sql.exec(`
      CREATE TABLE IF NOT EXISTS usage (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        day INTEGER NOT NULL,
        batches INTEGER NOT NULL CHECK (batches >= 0),
        bytes INTEGER NOT NULL CHECK (bytes >= 0),
        deletes INTEGER NOT NULL CHECK (deletes >= 0)
      ) STRICT
    `);
    ctx.storage.sql.exec("INSERT OR IGNORE INTO usage VALUES (1, unixepoch() / 86400, 0, 0, 0)");
    ctx.storage.sql.exec(`
      CREATE TABLE IF NOT EXISTS feedback_usage (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        day INTEGER NOT NULL,
        items INTEGER NOT NULL CHECK (items >= 0),
        bytes INTEGER NOT NULL CHECK (bytes >= 0)
      ) STRICT
    `);
    ctx.storage.sql.exec("INSERT OR IGNORE INTO feedback_usage VALUES (1, unixepoch() / 86400, 0, 0)");
  }

  // Synchronous SQL runs without interleaving. The storage output gate holds
  // the RPC response until commit. Never refund an ambiguous D1 outcome.
  reserve(bytes: number | null): number | null {
    const sql = this.ctx.storage.sql;
    sql.exec(`
      UPDATE usage SET day = unixepoch() / 86400, batches = 0, bytes = 0, deletes = 0
      WHERE day < unixepoch() / 86400
    `);
    const rows = bytes === null
      ? sql.exec<{ day: number }>(`
          UPDATE usage SET deletes = deletes + 1
          WHERE day = unixepoch() / 86400 AND deletes < ? RETURNING day
        `, dailyDeletes)
      : sql.exec<{ day: number }>(`
          UPDATE usage SET batches = batches + 1, bytes = bytes + ?
          WHERE day = unixepoch() / 86400 AND batches < ? AND bytes + ? <= ?
          RETURNING day
        `, bytes, dailyBatches, bytes, dailyBytes);
    return rows.toArray()[0]?.day ?? null;
  }

  // Feedback has its own daily allowance, so screenshots cannot starve telemetry.
  reserveFeedback(bytes: number): number | null {
    const sql = this.ctx.storage.sql;
    sql.exec(`
      UPDATE feedback_usage SET day = unixepoch() / 86400, items = 0, bytes = 0
      WHERE day < unixepoch() / 86400
    `);
    const rows = sql.exec<{ day: number }>(`
      UPDATE feedback_usage SET items = items + 1, bytes = bytes + ?
      WHERE day = unixepoch() / 86400 AND items < ? AND bytes + ? <= ?
      RETURNING day
    `, bytes, dailyFeedback, bytes, dailyFeedbackBytes);
    return rows.toArray()[0]?.day ?? null;
  }
}
