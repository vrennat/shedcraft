# In-app feedback

Shedcraft menu: Help > Send Feedback… (⇧⌘F), or the button at the right of the
status bar under a song. It opens a sheet with a text box, a screenshot choice
with a preview, and the exact metadata that goes along. Sending is always an
explicit click, works with development telemetry off, and never runs in the
background. A failed send keeps the text.

## What is sent

`POST /v1/feedback`, JSON, at most 3 MiB.

```json
{
  "schemaVersion": 1,
  "installId": "6a57294d-9367-4a79-93f5-5bdb87519a7b",
  "text": "…",
  "screenshot": { "type": "image/png", "data": "<base64>" },
  "metadata": {
    "appVersion": "0.1.0", "build": "1", "osVersion": "26.1", "hardwareModel": "Mac16,1",
    "screen": "song",
    "song": { "seconds": 215, "bpm": 120.5, "key": "A minor" }
  }
}
```

- `screenshot` and `metadata.song` are `null` when not sent or no song is open.
- `screen` is `home`, `song`, `chart` or `piano_roll`.
- The screenshot is this app's own window content, captured before the sheet
  opens. It can show what is on screen, including a song title in the window.
  The user sees a preview and can turn it off. No microphone audio is captured.
- No file names, paths or account data. The install ID is the same random ID as
  telemetry; the Worker stores only its HMAC tag.

## Worker

Text up to 5,000 characters, screenshots up to 2 MiB (PNG or JPEG, signature
checked). Five per install per rolling hour (D1), and a shared daily cap of 200
messages and 100 MiB (the `DailyQuota` object, separate from telemetry's
allowance). Rows live in D1 `feedback`, screenshots in R2 under
`feedback/<uuid>.png|jpg`. Both are removed after 90 days by the daily cron, and
`DELETE /v1/installs/<id>` removes an install's feedback and screenshots too.
No IP addresses or headers are stored.

## Setup (Tanner runs these; nothing here has been deployed)

```bash
cd telemetry
bunx wrangler r2 bucket create shedcraft-feedback
bunx wrangler d1 migrations apply shedcraft-telemetry --remote
bunx wrangler deploy
```

Then set the app's address in `project.yml` (`ShedFeedbackURL`, for example
`https://<worker-host>/v1/feedback`) and run `xcodegen generate`. While it is
empty the sheet opens, but Send reports that this build can't send feedback.

Read feedback (replace `--remote` with `--local` for a dev database):

```bash
bunx wrangler d1 execute shedcraft-telemetry --remote \
  --command "SELECT datetime(received_at,'unixepoch'), screen, message, screenshot_key FROM feedback ORDER BY received_at DESC LIMIT 20"
bunx wrangler r2 object get shedcraft-feedback/<screenshot_key> --remote --file shot.png
```
