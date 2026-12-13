# Practice player decisions

2026-12-13 · Tanner designated Signalsmith as the provisional M1 default pending
the blind listening test. Codex used one randomized duplicate per triplet until
the Bungee dependency checkout is available. See [measurement notes](bakeoff.md).

## M2 · 2026-12-13 · Tanner

- Ship Signalsmith (MIT) as the default, Bungee Basic (MPL-2.0 with
  EIGEN_MPL2_ONLY) and Apple's AUTimePitch. Keep the choice in Settings for
  new recordings and in project.json per song. Switch on the running loop
  with a short crossfade. Compare all three blind. Exclude GPL Rubber Band.
- Use the Tape deck pack for the icon, paint orange controls and README
  lockup with “Learn songs by ear.” Artwork is Apache-2.0. Fonts retain OFL.
  Preserve the accessible data colors. Keep proofs and web previews out of builds.
- Never distribute weights, including permissively licensed ones. Offer a
  license sheet and opt-in pinned HTTPS download, verifying SHA-256 before
  use under ~/Library/Application Support/Shedcraft/Models/<id>/.

## M2 implementation · 2026-12-13 · Codex

- Use a provisional CPU-only Core ML runner behind StemSeparator. A
  [revisioned model index](https://huggingface.co/mlboydaisuke/coreml-zoo/blob/0ec3e8810048ca0c5f86ef598942634306a9e2f3/models.json)
  supplies a byte count and SHA-256. The sandbox lacks MLX, weights and a
  PyTorch reference. No comparative quality or runtime decision is final.
  Validate the pin and compare the backends before release.
- Use Bungee's output resampling. Input resampling missed the half-speed
  minus-three-semitone check by 6.80 cents. Output resampling missed by
  0.005 cents on the same fixture.
- Use immutable, UUID-qualified stem WAV names to keep undo and interrupted
  saves from replacing an earlier mix. Preserve M1's 128-frame absolute
  waveform peaks in a checksummed float32 file keyed to the decoded source.
