# Development telemetry v1 (historical protocol)

Shedcraft 0.1.0 sends no telemetry. The app has no diagnostics switch or
pending event queue. See [in-app feedback](feedback.md) for the separate
messages you can send from Help.

The rest of this document records the earlier development protocol from
[Amendment 4](DECISIONS.md). The Worker still defines these routes.

## POST /v1/events

Send UTF-8 `application/json`, at most 65,536 bytes and 1–50 events. All keys
shown are required for their object. Extra keys or invalid values reject the
whole batch. This example includes every event shape.

```json
{
  "schemaVersion": 1,
  "installId": "6a57294d-9367-4a79-93f5-5bdb87519a7b",
  "appVersion": "0.3.0",
  "osVersion": "15.4",
  "hardwareModel": "Mac16,1",
  "events": [
    { "name": "crash", "kind": "signal", "count": 1 },
    { "name": "hang", "maxDurationMs": 2600, "count": 2 },
    { "name": "audio_overload", "count": 4 },
    { "name": "timing", "operation": "open", "durationMs": 140 },
    { "name": "installed_models", "models": ["beat_this_small0", "basic_pitch"] },
    { "name": "feature_use", "feature": "loop", "count": 8 }
  ]
}
```

- `schemaVersion` is the number 1. Generate a random, hyphenated UUIDv4 per
  install. The Worker normalizes it to lowercase. Keep it private.
- `appVersion` matches `^0\.\d{1,4}(?:\.\d{1,4})?$`, `osVersion` matches
  `^\d{1,2}\.\d{1,2}(?:\.\d{1,2})?$`. Use a machine identifier matching
  `^(?:Mac|MacBookAir|MacBookPro|Macmini|MacPro|iMac)\d{1,2},\d{1,2}$`.
- Counts are positive integers. Limit each batch to 1,000 occurrences in total,
  counting each event without a count as one. Durations are integer milliseconds
  0–86,400,000. Report the longest hang in `maxDurationMs`.
- `kind` accepts `signal`, `exception`, `other`. `operation` accepts `open`,
  `separation`, `analysis`.
- `models` is a unique subset of `beat_this_small0`, `basic_pitch`,
  `htdemucs_v4_4stem`, `btc`, `roformer`. Use `[]` for none.
- `feature` accepts `play`, `loop`, `stretch`, `pitch_shift`, `marker`, `export`,
  `stem_mix`, `drum_lock`, `mic_restart`, `beats`, `chords`, `sections`,
  `transcribe`, `youtube`.

### Admission and responses

D1 enforces three accepted batches per install in a rolling five minutes.
All installs also share **3,000 batch reservations and 2,097,152 bytes per
UTC day**. Both limits apply. A single SQLite Durable Object named `global`
reserves capacity before D1. It persists only the day and aggregate counters.
Changing or deleting an ID cannot restore shared capacity.

The byte charge covers the UTF-8 bytes of the stored install tag, app and OS
versions, hardware model and reserialized events, plus eight bytes each for
the schema version and receipt time. SQLite pages, indexes and backups add
overhead. These initial development limits bound daily data growth even with
large batches or a flood of small ones. They do not cap platform charges
for incoming requests. A public caller can exhaust the shared allowance.

A reservation stays spent if D1 rejects the install, fails or gives an
uncertain result. An insert crossing midnight must match the UTC day of
its reservation. Invalid payloads never reserve capacity.

- 204 means stored.
- 400, 413 and 415 indicate invalid data, excessive size and wrong media type.
- 429 means a limit was reached or the reservation expired.
- 503 means the service could not confirm the operation. Drop failed uploads.

### Privacy and retention

Never send audio, microphone data, filenames, paths, titles, YouTube URLs or
IDs, chords, marker content, crash text, stacks, or song or person identifiers.
The Worker replaces the lowercase UUID with a 64-character hex HMAC-SHA-256
tag for storage, rate checks and deletion. D1 holds the tag, validated
diagnostics and server receipt time. The tag links batches for one install.
The Worker stores no IP addresses, user agents or request headers.

Daily cleanup at 03:17 UTC removes batches strictly older than 90 days,
oldest first, in up to 20 queries of 500 rows. A larger backlog carries
over to the next run. Deletion and cleanup affect live D1 data. Cloudflare
[D1 Time Travel](https://developers.cloudflare.com/d1/reference/time-travel/)
can recover earlier database states for seven days on Free or 30 on Paid.

## Other routes

- `DELETE /v1/installs/:id` returns 204 even if absent. Anyone with the UUID
  can delete that install’s data. Use a cryptographically random UUIDv4.
  Stop sending and discard pending batches before deletion. Keep the old ID
  private until 204, then replace it. Erasure clears the per-install history.
  A separate daily limit allows 1,000 DELETE attempts across all IDs, including
  misses, so uploads cannot consume deletion capacity. Retry after UTC midnight
  on 429 or later on 503. Malformed IDs return 400.
- `GET /v1/health` returns `{"ok":true}` for a running Worker.
- `GET /v1/summary` requires `Authorization: Bearer <SUMMARY_TOKEN>` or returns
  401. It returns `{"counts":[{"name":"audio_overload","count":4}]}` grouped
  by event name over the last 90 days. Treat counts as untrusted reports.
  Anyone can submit valid events.
