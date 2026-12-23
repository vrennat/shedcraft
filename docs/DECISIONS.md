# Shedcraft decisions

Binding product decisions by the owner, Tanner, unless marked otherwise. Where these
conflict with `SPEC.md` or `SPEC-APPENDIX.md`, this file wins. Newest amendments are at the end.

## Founding decisions (2026-12-13)

- Native macOS app first (Apple Silicon, macOS 15+). No Mac App Store build; direct, Developer ID–signed and notarized `.dmg`.
- Free and open source under Apache-2.0. No paid tier, subscription or accounts.
- No GPL/AGPL code dependencies; LGPL only if never linked into the app.
- Original name (Shedcraft) and original UI. Transcribe! is a functional reference, not something to copy.
- No built-in YouTube *downloader*. A helper may call a yt-dlp the user installed themselves, or link to it.
- Notation: v1 = chord chart + MIDI/MusicXML/PDF export. A score/tab view synced to the recording is v1.x; a notation editor is v2.
- Spec acceptance numbers are "measure and report" unless they are hard correctness checks.

## Amendments (2026-12-13, override SPEC.md)

1. **Build straight through M1–M5.** No human gate between milestones; each milestone still ends with green tests and a runnable app. Human acceptance sessions in SPEC.md become a single session after M5.
2. **Ship no model weights at all.** Every model (Beat This!, Basic Pitch, HTDemucs, BTC, …) is a SHA-256-verified download, fetched automatically when a recording is imported, with no prompt (Tanner). The app must open, play, loop, stretch, pitch-shift, mark, export and run DSP chords/sections with zero models installed. A failed download leaves the rest of the app working.
3. **Signing.** Builds are Developer ID signed and notarized from M1. The signing identity and notary credentials come from the owner's keychain / environment at build time and are never committed. Scripts must work unsigned (ad-hoc) when those are absent.
4. **Dev-phase telemetry (on by default, opt-out).** This replaces "no telemetry" in SPEC.md for pre-1.0 builds only; telemetry is removed before 1.0, which ships privacy-first.
   - Sent: crashes and hangs, audio overload counts, timings (open, separation, analysis), installed models, feature-use counts, app version, OS and hardware model.
   - Never sent: audio, file names, paths or titles, YouTube URLs or IDs, mic data, chord/marker content, or anything that identifies a song or a person. A random install ID only, rotatable from Settings.
   - First-launch notice, a Settings toggle that stops all sending immediately, and a "View pending telemetry" panel showing exact payloads. Batched, sent at most every few minutes, dropped (not queued forever) when offline.
   - Endpoint: a Cloudflare Worker + D1 in `telemetry/` in this repo (TypeScript strict, parameterized SQL, schema-validated payloads, size and rate limits, no IP storage).
5. **YouTube mode (M5).** Paste a YouTube link to practice along using YouTube's official embedded player in a WKWebView: play/pause, seek, YouTube's own speed (0.25–2x), A–B loops, markers, count-in and mic auto-restart (loop control only, no stem gating). Pitch shift, stems, drum-lock, beat/chord analysis and the waveform need a local file; the UI says so and points to the yt-dlp helper. Never capture, extract or record YouTube audio or video. Verify early in M5 that the embedded player works from a native app (YouTube may require the embedding app to identify itself); if it does not, report and stop rather than work around it.

## Amendment (2026-12-14)

6. **macOS 26 is the minimum.** Earlier versions are not supported. This replaces macOS 15+ here and in SPEC.md.
7. **YouTube songs are downloaded, not embedded** (Tanner, after trying YouTube mode). This replaces amendment 5, including its "never capture" rule, and the SPEC non-goal on online audio. The app runs the user's own yt-dlp (still none bundled) and opens the audio as a local recording.
8. **No backwards compatibility before 1.0** (Tanner). There are no saved projects to protect: change the project format and internal interfaces outright, with no fallbacks, migrations or legacy readers.
9. **Live displays never pause for input** (Tanner). Anything that redraws on a clock uses `liveTimer`, or `DisplayRefresh` for what follows the screen's refresh rate, so it keeps moving during drags, sliders and menus.
10. **The app may ship weights** (Tanner, 2026-12-14). Bundling or downloading them is fine wherever it makes sense, especially for anything custom-trained. This replaces "ship no model weights" in amendment 2; the rest of that amendment stands.

## Amendment (2026-12-15)

11. **Use Apple AUTimePitch alone for time stretching and pitch shifting** (Tanner).
    In the [blind comparison](https://github.com/vrennat/shedcraft/pull/14), one model
    listener rated 27 renders of three excerpts at three speeds. Apple won 5 of 9
    comparisons, Signalsmith 2 and Bungee 2. The margin is small and the same
    excerpts recur. Tanner chose to cut the two vendored dependencies. Remove
    engine selection from the app, projects and the telemetry in amendment 4.
    Other engines can return if a human listening test disagrees.
12. **Build recording-synced notation and piano roll editing now** (Tanner). This supersedes the founding notation schedule for the native staff and guitar/bass tab viewer and editing transcribed notes in the piano roll. Keep edits with the song through analysis and include them in MusicXML and MIDI. Direct score and tab entry remain outside this change.
13. **Version saved projects** (Tanner, 2026-12-15). This supersedes amendment 8 for project files. Shedcraft must recognize breaking changes and handle them gracefully. For 0.1.1, the implementation uses format 3, upgrades 0.1.0 projects on save and preserves the previous metadata. Format 4 follows 0.1.1. See [project compatibility](SPEC-APPENDIX.md#project-compatibility).
