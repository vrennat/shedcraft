<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Resources/Brand/logos/lockup-reverse.svg">
  <img src="Resources/Brand/logos/lockup.svg" alt="Shedcraft" width="320">
</picture>

Learn songs by ear.

An offline music practice player for Apple Silicon, macOS 15+. Apache-2.0.

With Xcode 16+ selected, run from the repository root.

```sh
swift test
xcodebuild -project Shedcraft.xcodeproj -scheme ShedApp -derivedDataPath .build/Xcode CODE_SIGNING_ALLOWED=NO build
open .build/Xcode/Build/Products/Debug/Shedcraft.app
```

The checked-in project shares the SwiftPM sources. After changing project.yml
or adding source files regenerate with XcodeGen 2.49 (`xcodegen generate`).

## Practice

Open a local recording with Command-O. Click either waveform to move the tape
anchor. Drag to create a loop, drag its edges to adjust it, or Shift-drag to scrub.
Pinch the main waveform or use the zoom slider. Space plays or stops at the
anchor. Shift-Space pauses in place. I and O set loop points, L toggles looping,
and Backspace restarts with the selected count-in. B taps the tempo and adds
a beat marker. M adds a bar and Shift-M adds a section. The manual grid uses
four beats per bar. See [the shortcut map](docs/SPEC-APPENDIX.md#a2-canonical-keyboard--foot-pedal-shortcut-map)
for the other M1 actions. Stem controls arrive with M2.

Connect MIDI devices before opening a track. Choose an action in MIDI learn and
press a note or controller. Bindings persist across projects. They stay active
during text entry. Keyboard shortcuts yield to the text editor.

Command-S creates a new .shed package and enables autosave after three seconds
of inactivity. Keep the source recording. Reopening checks its SHA-256 and
decoded format. Save a Copy preserves a separate project after a conflict.
Command-E exports to a **new** WAV or M4A path. The active trainer speed applies
during playback. The click, count-in and reference tone are monitor-only.

The pre-release diagnostics controls are in Settings. This build has a no-op
client, no sender, and no model dependencies.

## Verification and packaging

```sh
scripts/check-licenses.sh
scripts/test-offline.sh
scripts/test-dsp.sh --rtsan
```

The offline runner checks for an explicit socket denial before running Swift
Testing and the C++ render probe. Use `--already-restricted` inside an existing
outbound-denied sandbox. RTSan requires a compatible Clang or Homebrew LLVM 20+.
See the [M1 results and manual checks](docs/m1-verification.md) and
[blind listening protocol](docs/bakeoff.md).

Run `scripts/package-dmg.sh` without release variables for an unsigned local
image in .build/distribution. Move an existing image before rerunning. For an
authorized release, SHED_DEVELOPER_ID selects a Developer ID Application
identity and SHED_NOTARY_PROFILE selects a stored notarytool keychain profile.
Supplying the profile submits the disk image to Apple and staples the ticket.
Keep credentials outside the repository.
