# In-app feedback

Choose **Help → Send Feedback…** (Command-Shift-F) and describe what happened.
Review **Sent with your message**, then click **Send** or press Command-Return.
If sending fails, the text stays in the form so you can retry. Shedcraft 0.1.0
sends no automatic diagnostics.

## What goes with your message

- The app version and build, macOS version, Mac model and current app screen.
- If a song is open, its length, tempo and starting key (when known).
  The app leaves file names and paths out of these details. It never
  attaches recording or microphone audio.
- A random installation ID links messages from the same installation.
  To use a new ID for future messages, close the form and choose
  **Shedcraft → Settings… → Reset Feedback ID**. Earlier messages stay
  on the server until removed.

**Include a screenshot of this window** is off by default. Shedcraft takes
a local snapshot of its own window just before the form opens. Check the box
to preview and attach it. Look for song titles, file names, links or other
personal details in the preview and your text before sending. Uncheck the
box to leave the image out.

## Request format

`POST /v1/feedback`, JSON, at most 3 MiB.

```json
{
  "schemaVersion": 1,
  "installId": "6a57294d-9367-4a79-93f5-5bdb87519a7b",
  "text": "…",
  "screenshot": null,
  "metadata": {
    "appVersion": "0.1.0", "build": "1", "osVersion": "26.1", "hardwareModel": "Mac16,1",
    "screen": "song",
    "song": { "seconds": 215, "bpm": 120.5, "key": "A minor" }
  }
}
```

An attached `screenshot` has a `type` of `image/png` or `image/jpeg` and
base64-encoded `data`. The `screen` is `home`, `song`, `chart` or `piano_roll`.
Without an open song, `metadata.song` is `null`. An unknown key is `null`.

## Storage and retention

The [feedback service](../telemetry/src/index.ts) stores a keyed hash of the
installation ID, the text and metadata in D1, and any screenshot in R2. It
accepts up to 5,000 characters and a 2 MiB screenshot, with five submissions
per ID per rolling hour and shared daily limits of 200 messages and 100 MiB.

Daily cleanup removes messages and associated screenshots older than 90 days.
The service also supports `DELETE /v1/installs/<id>` to remove data for an ID.
Keep the ID private. Resetting it in Settings only changes the local ID.
