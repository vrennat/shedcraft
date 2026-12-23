import Foundation
import Observation
import os
import ShedAudio
import ShedCore

/// The library as the app sees it: the songs the opening screen lists, and a
/// queue that writes to it in order, away from the main thread.
@MainActor @Observable final class Shelf {
  let library: Library
  private(set) var entries = [LibraryEntry]()
  var removalFailure: String?
  var recoveryNotice: (errors: [ProjectFormatError], folder: URL)?
  @ObservationIgnored private var queue: Task<Void, Never>?

  init(_ library: Library) { self.library = library }

  /// `done` hears of each failure, or nil once the work succeeds.
  func enqueue(
    _ work: @escaping @Sendable (Library) throws -> Void,
    done: @escaping @MainActor (String?) async -> Void = { _ in }
  ) {
    let previous = queue
    let library = library
    queue = Task.detached(priority: .utility) {
      await previous?.value
      var failure: String?
      do { try work(library) } catch {
        failure = error.localizedDescription
        Logger(subsystem: "org.shedcraft.macos", category: "library")
          .error("Library write failed: \(error.localizedDescription, privacy: .public)")
      }
      await done(failure)
    }
  }

  /// Returns once every write queued so far has finished.
  func settled() async { await queue?.value }

  func reload() async {
    await settled()
    await readEntries()
  }

  private func readEntries() async {
    let library = library
    entries = await Task.detached(priority: .userInitiated) { library.entries() }.value
  }

  func remove(_ entry: LibraryEntry) {
    enqueue({ try $0.forget(entry) }) { [weak self] error in
      guard let self else { return }
      if error == nil {
        entries.removeAll { $0.id == entry.id }
      } else {
        await readEntries()
      }
      removalFailure = error
    }
  }
}

/// Remembers one open song: a recording's whole state, or where a saved project
/// was left. Changes are written a second after they stop.
@MainActor final class Memory {
  private let shelf: Shelf
  private let track: Track
  /// Only accessed on the serial shelf queue. Each save sees the result of
  /// the preceding one, even if both were enqueued before the first finished.
  private let version: OSAllocatedUnfairLock<Project?>
  private let opened = Date()
  private let waveform: [UInt8]
  private var project: URL?
  private var pending: (state: Project, timing: BeatGrid, assets: [UUID: StemAsset])?
  private var scheduled: Task<Void, Never>?
  /// Until the queue drains, undo can restore the last accepted state while
  /// a newer state is still on its way to disk.
  private var outstanding = 0
  /// What the library last accepted, so an unchanged song is not written again.
  private var written: (state: Project, project: URL?)?
  /// Why the last write failed, or nil when the library holds the latest state.
  private(set) var failure: String?
  var reported: (String?) -> Void = { _ in }

  init(shelf: Shelf, track: Track, project: URL?) {
    self.shelf = shelf
    self.track = track
    version = OSAllocatedUnfairLock(initialState: track.diskState)
    self.project = project
    waveform = Self.waveform(track.peaks)
  }

  func note(_ state: Project, timing: BeatGrid, assets: [UUID: StemAsset], project: URL?) {
    if project != self.project {
      // Saved as a project: the project holds the state from now on.
      if self.project == nil {
        shelf.enqueue { [version] library in
          try library.forgetIfUnchanged(version.withLock { $0 })
        }
      }
      self.project = project
      pending = (state, timing, assets)
      flush()
      return
    }
    if outstanding == 0, failure == nil, let written, written.state == state,
      written.project == project
    {
      pending = nil
      scheduled?.cancel()
      scheduled = nil
      return
    }
    pending = (state, timing, assets)
    guard scheduled == nil else { return }
    scheduled = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(1)) } catch { return }
      self?.flush()
    }
  }

  func flush() {
    scheduled?.cancel()
    scheduled = nil
    guard let (state, timing, assets) = pending else { return }
    pending = nil
    let summary = Self.summary(
      state, timing: timing, waveform: waveform, opened: opened, project: project)
    outstanding += 1
    let done: @MainActor (String?) -> Void = { [weak self, project] error in
      self?.record(error, written: (state, project))
    }
    if let project {
      let id = state.id
      shelf.enqueue({ try $0.remember(project: project, id: id, summary: summary) }, done: done)
    } else {
      shelf.enqueue({ [version, track] library in
        try version.withLock {
          try library.remember(state, replacing: &$0, track: track, assets: assets, summary: summary)
        }
      }, done: done)
    }
  }

  /// Returns once every write queued so far has finished.
  func settled() async { await shelf.settled() }

  private func record(_ error: String?, written attempt: (state: Project, project: URL?)) {
    outstanding -= 1
    if error == nil { written = attempt }
    guard failure != error else { return }
    failure = error
    reported(error)
  }

  nonisolated static func summary(
    _ p: Project, timing: BeatGrid, waveform: [UInt8], opened: Date, project: URL?
  ) -> LibrarySummary {
    let n = Double(p.primarySource.frameCount)
    let name = ((project?.lastPathComponent ?? p.primarySource.name) as NSString)
      .deletingPathExtension
    let video = name.firstMatch(of: /\ \[[A-Za-z0-9_-]{11}\]$/)
    let key = p.keys.max { $0.endFrame - $0.startFrame < $1.endFrame - $1.startFrame }
    // The library hides an entry with any other tempo.
    let bpm = (p.beatGrid == nil ? p.bpm : timing.typicalBPM(rate: p.primarySource.sampleRate))
      .flatMap { (20...400).contains($0) ? $0 : nil }
    return LibrarySummary(
      title: video.map { String(name[..<$0.range.lowerBound]) } ?? name,
      origin: project != nil ? .project : video != nil ? .youtube : .file,
      opened: opened, waveform: waveform,
      loop: p.loop ? Double(p.a) / n...Double(p.b) / n : nil,
      musicalKey: key.map { ChordSymbol.name($0.tonicPitchClass) + ($0.isMinor ? " minor" : " major") },
      bpm: bpm,
      seconds: n / p.primarySource.sampleRate, leftOff: leftOff(p, timing: timing))
  }

  /// "Verse ending · 85% speed", "Bars 17–24", "Not looped yet".
  nonisolated static func leftOff(_ p: Project, timing: BeatGrid) -> String {
    let speed = p.speedRatio == 1 ? "" : " · \(Int((p.speedRatio * 100).rounded()))% speed"
    guard p.loop else {
      return p.anchor > 0 ? "From " + clock(p.anchor, p) + speed : "Not looped yet"
    }
    if let saved = p.savedLoops.first(where: { $0.a == p.a && $0.b == p.b }) {
      return saved.name + speed
    }
    if let section = p.sections.first(where: { $0.startFrame == p.a && $0.endFrame == p.b }) {
      return section.label + speed
    }
    let first = timing.index(at: p.a).map { timing.beats[$0].barNumber } ?? 0
    let last = timing.index(at: p.b - 1).map { timing.beats[$0].barNumber } ?? 0
    guard first > 0 else { return clock(p.a, p) + "–" + clock(p.b, p) + speed }
    return (first == last ? "Bar \(first)" : "Bars \(first)–\(last)") + speed
  }

  nonisolated static func clock(_ frame: Int64, _ p: Project) -> String {
    let seconds = Int(Double(frame) / p.primarySource.sampleRate)
    return String(format: "%d:%02d", seconds / 60, seconds % 60)
  }

  nonisolated static func waveform(_ peaks: [Float], count: Int = 160) -> [UInt8] {
    guard !peaks.isEmpty else { return [] }
    let buckets = (0..<count).map { i in
      peaks[(i * peaks.count / count)..<max(i * peaks.count / count + 1, (i + 1) * peaks.count / count)]
        .max() ?? 0
    }
    let top = max(buckets.max() ?? 0, 1e-6)
    return buckets.map { UInt8(min(255, ($0 / top * 255).rounded())) }
  }
}
