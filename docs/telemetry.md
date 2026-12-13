# Development telemetry v1

[Amendment 4](DECISIONS.md) applies only before 1.0. Show the first-launch notice,
let users inspect pending batches and opt out immediately, send at most every
few minutes, and drop offline batches. Remove telemetry before 1.0.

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
    { "name": "stretch_engine", "engine": "signalsmith" },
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
- Counts are integers 1–1,000,000. Durations are integer milliseconds
  0–86,400,000. Report the longest hang in `maxDurationMs`.
- `kind` accepts `signal`, `exception`, `other`. `operation` accepts `open`,
  `separation`, `analysis`. `engine` accepts `signalsmith`, `bungee`, `au_time_pitch`.
- `models` is a unique subset of `beat_this_small0`, `basic_pitch`,
  `htdemucs_v4_4stem`, `btc`, `roformer`. Use `[]` for none.
- `feature` accepts `play`, `loop`, `stretch`, `pitch_shift`, `marker`, `export`,
  `stem_mix`, `drum_lock`, `mic_restart`, `beats`, `chords`, `sections`,
  `transcribe`, `youtube`.

D1 accepts three batches per install in a rolling five minutes. Responses are
204 on success, 400 for invalid data, 413 for size, 415 for media type and
429 for the limit. A new ID has its own quota.

Never send audio, microphone data, filenames, paths, titles, YouTube URLs or
IDs, chords, marker content, crash text, stacks, or song or person identifiers.
The Worker stores only validated data and server receipt time. It stores no
IP addresses, user agents or headers. Keep request logs and tracing disabled.
Daily cleanup at 03:17 UTC deletes batches older than 90 days.

## Other routes

- `DELETE /v1/installs/:id` returns 204 even if absent. Possession of the UUID
  permits deletion. Stop sends, discard pending batches, delete the old ID
  (including its quota history), then switch to a fresh ID.
- `GET /v1/health` returns `{"ok":true}` for a running Worker.
- `GET /v1/summary` requires `Authorization: Bearer <SUMMARY_TOKEN>` or returns
  401. It returns `{"counts":[{"name":"audio_overload","count":4}]}` grouped
  by event name over the last 90 days. Each event contributes its count or 1.

## Owner deployment

```sh
cd telemetry
bun install --frozen-lockfile
bun run typecheck
bun run test
bun run wrangler login
bun run wrangler d1 create shedcraft-telemetry --update-config=false
sed -i '' 's/REPLACE_WITH_D1_DATABASE_ID/<D1_DATABASE_ID>/' wrangler.jsonc
bun run wrangler d1 migrations apply DB --remote
bun run wrangler secret put SUMMARY_TOKEN
bun run wrangler deploy
```
