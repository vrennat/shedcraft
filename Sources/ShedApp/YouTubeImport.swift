import AppKit
import SwiftUI

struct VideoLink {
  let id: String
  init?(_ text: String) {
    guard let url = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
      url.scheme == "https", url.user == nil, url.password == nil, url.port == nil,
      let host = url.host?.lowercased()
    else { return nil }
    let parts = url.path.split(separator: "/")
    let candidate: String?
    switch host {
    case "youtu.be" where parts.count == 1:
      candidate = String(parts[0])
    case "youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com":
      if url.path == "/watch" {
        candidate = url.queryItems?.first { $0.name == "v" }?.value
      } else if parts.count == 2 && ["shorts", "embed", "live"].contains(String(parts[0])) {
        candidate = String(parts[1])
      } else {
        return nil
      }
    default: return nil
    }
    guard let candidate, candidate.wholeMatch(of: /[a-zA-Z0-9_-]{11}/) != nil else { return nil }
    id = candidate
  }
}

/// Runs the user's own yt-dlp. Nothing is bundled.
enum YouTubeDownload {
  struct Failure: LocalizedError {
    let errorDescription: String?
  }
  static let searchPath = [
    "/opt/homebrew/bin", "/usr/local/bin",
    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin").path,
  ]
  static func installed() -> URL? {
    searchPath.map { URL(fileURLWithPath: $0).appendingPathComponent("yt-dlp") }
      .first { FileManager.default.isExecutableFile(atPath: $0.path) }
  }
  static func arguments(_ link: VideoLink, folder: URL) -> [String] {
    [
      "--ignore-config", "--no-playlist", "--match-filter", "!is_live",
      // Formats AVFoundation opens without conversion.
      "--format", "ba[ext=m4a]/b[ext=mp4]",
      "--paths", folder.path, "--output", "%(title).150B [%(id)s].%(ext)s",
      "--newline", "--progress", "--progress-template", "download:SHED %(progress._percent_str)s",
      "--no-simulate", "--print", "after_move:FILE %(filepath)s",
      "--", "https://www.youtube.com/watch?v=\(link.id)",
    ]
  }
  static func run(
    _ link: VideoLink, tool: URL, folder: URL,
    progress: @escaping @MainActor (Double) -> Void
  ) async throws -> URL {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let process = Process()
    let pipe = Pipe()
    process.executableURL = tool
    process.arguments = arguments(link, folder: folder)
    // Apps launched from Finder lack the shell PATH that yt-dlp needs for ffmpeg and deno.
    var environment = ProcessInfo.processInfo.environment
    environment["PATH"] = (searchPath + ["/usr/bin", "/bin"]).joined(separator: ":")
    process.environment = environment
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    return try await withTaskCancellationHandler {
      var file: URL?
      var error = "yt-dlp could not download this video. Live streams are not supported."
      for try await line in pipe.fileHandleForReading.bytes.lines {
        if line.hasPrefix("FILE ") {
          file = URL(fileURLWithPath: String(line.dropFirst(5)))
        } else if line.hasPrefix("SHED "),
          let percent = Double(
            line.dropFirst(5).trimmingCharacters(in: CharacterSet(charactersIn: " %")))
        {
          await progress(percent / 100)
        } else if line.hasPrefix("ERROR:") {
          error = line
        }
      }
      process.waitUntilExit()
      try Task.checkCancellation()
      guard process.terminationStatus == 0, let file else {
        throw Failure(errorDescription: error)
      }
      return file
    } onCancel: {
      process.terminate()
    }
  }
}

@MainActor @Observable final class YouTubeImport {
  var link = ""
  var message = ""
  var fraction = 0.0
  private(set) var job: Task<Void, Never>?
  var opened: (URL) -> Void = { _ in }

  func start() {
    guard job == nil else { return }
    guard let video = VideoLink(link) else {
      message = "Paste an https link to one YouTube video."
      return
    }
    guard let tool = YouTubeDownload.installed() else {
      message = "Install yt-dlp first: brew install yt-dlp deno"
      return
    }
    let folder = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Shedcraft")
    message = "Downloading…"
    fraction = 0
    job = Task {
      defer { job = nil }
      do {
        let file = try await YouTubeDownload.run(video, tool: tool, folder: folder) {
          self.fraction = $0
        }
        message = ""
        link = ""
        opened(file)
      } catch {
        message = Task.isCancelled ? "" : error.localizedDescription
      }
    }
  }
  func cancel() { job?.cancel() }
}

struct YouTubeImportView: View {
  @Bindable var model: YouTubeImport
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      TextField("YouTube link", text: $model.link).onSubmit { model.start() }
      if model.job != nil { ProgressView(value: model.fraction) }
      Text(model.message).font(.callout).foregroundStyle(.secondary).lineLimit(4)
        .textSelection(.enabled)
      HStack {
        Text("Saves audio to Music/Shedcraft. Use only recordings you have the right to download.")
          .font(.caption).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        Spacer()
        if model.job != nil { Button("Cancel") { model.cancel() } }
        Button("Download") { model.start() }.buttonStyle(.borderedProminent)
          .disabled(model.job != nil || model.link.isEmpty)
      }
    }.padding(20).frame(width: 520)
  }
}
