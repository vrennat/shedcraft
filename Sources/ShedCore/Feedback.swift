import Foundation

/// A random identifier for feedback the user chooses to send.
@MainActor public final class FeedbackIdentity {
  private let defaults: UserDefaults
  public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

  public var installation: UUID {
    if let text = defaults.string(forKey: "diagnostics.id"), let id = UUID(uuidString: text) {
      return id
    }
    let id = UUID()
    defaults.set(id.uuidString, forKey: "diagnostics.id")
    return id
  }
  public func rotate() {
    defaults.removeObject(forKey: "diagnostics.id")
  }
}

/// Which part of the app was showing when feedback began.
public enum FeedbackScreen: String, Codable, Sendable, CaseIterable {
  case home, song, chart
  case pianoRoll = "piano_roll"

  public var label: String {
    switch self {
    case .home: "Home"
    case .song: "Song"
    case .chart: "Chart"
    case .pianoRoll: "Piano roll"
    }
  }
}

/// What an open song contributes: its length, tempo and key. Never its name or location.
public struct FeedbackSong: Codable, Equatable, Sendable {
  public var seconds: Int
  public var bpm: Double
  public var key: String?

  public init(seconds: Int, bpm: Double, key: String?) {
    self.seconds = max(0, seconds)
    self.bpm = (bpm * 10).rounded() / 10
    self.key = key
  }

  // The Worker requires the key field even before analysis has found a key.
  enum CodingKeys: String, CodingKey { case seconds, bpm, key }
  public func encode(to encoder: any Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(seconds, forKey: .seconds)
    try c.encode(bpm, forKey: .bpm)
    try c.encode(key, forKey: .key)
  }

  /// "A minor", "Eb major".
  public static func keyName(tonic: Int, isMinor: Bool) -> String {
    let names = ["C", "C#", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"]
    return names[((tonic % 12) + 12) % 12] + (isMinor ? " minor" : " major")
  }
}

public struct FeedbackMetadata: Codable, Equatable, Sendable {
  public var appVersion: String
  public var build: String
  public var osVersion: String
  public var hardwareModel: String
  public var screen: FeedbackScreen
  public var song: FeedbackSong?

  public init(
    appVersion: String, build: String, osVersion: String, hardwareModel: String,
    screen: FeedbackScreen, song: FeedbackSong?
  ) {
    self.appVersion = appVersion
    self.build = build
    self.osVersion = osVersion
    self.hardwareModel = hardwareModel
    self.screen = screen
    self.song = song
  }

  /// Every field in the order it is shown, as the user reads it.
  public var lines: [(name: String, value: String)] {
    var out = [
      ("App", "\(appVersion) (\(build))"), ("macOS", osVersion), ("Mac", hardwareModel),
      ("Screen", screen.label),
    ]
    if let song {
      let minutes = song.seconds / 60
      out.append(
        (
          "Song",
          String(format: "%d:%02d, %g BPM", minutes, song.seconds % 60, song.bpm)
            + (song.key.map { ", \($0)" } ?? "")
        ))
    } else {
      out.append(("Song", "None open"))
    }
    return out
  }

  // The server requires both optional fields, so absence is written as null.
  enum CodingKeys: String, CodingKey { case appVersion, build, osVersion, hardwareModel, screen, song }
  public func encode(to encoder: any Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(appVersion, forKey: .appVersion)
    try c.encode(build, forKey: .build)
    try c.encode(osVersion, forKey: .osVersion)
    try c.encode(hardwareModel, forKey: .hardwareModel)
    try c.encode(screen, forKey: .screen)
    try c.encode(song, forKey: .song)
  }
}

public struct FeedbackScreenshot: Codable, Equatable, Sendable {
  public enum Kind: String, Codable, Sendable {
    case png = "image/png"
    case jpeg = "image/jpeg"
  }
  public var type: Kind
  /// The file bytes, base64 in the JSON body.
  public var data: Data

  public init(type: Kind, data: Data) {
    self.type = type
    self.data = data
  }

  enum CodingKeys: String, CodingKey { case type, data }
  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    type = try c.decode(Kind.self, forKey: .type)
    let text = try c.decode(String.self, forKey: .data)
    guard let bytes = Data(base64Encoded: text) else {
      throw DecodingError.dataCorruptedError(forKey: .data, in: c, debugDescription: "base64")
    }
    data = bytes
  }
  public func encode(to encoder: any Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(type, forKey: .type)
    let elide = encoder.userInfo[FeedbackPayload.elideScreenshot] as? Bool ?? false
    try c.encode(elide ? "<\(data.count) bytes>" : data.base64EncodedString(), forKey: .data)
  }
}

public enum FeedbackLimits {
  public static let textLength = 5_000
  /// The server accepts 2 MiB. Stay under it with room for the encoding.
  public static let screenshotBytes = 1_900_000
}

/// The exact request body for `POST /v1/feedback`.
public struct FeedbackPayload: Encodable, Equatable, Sendable {
  public var schemaVersion = 1
  public var installId: String
  public var text: String
  public var screenshot: FeedbackScreenshot?
  public var metadata: FeedbackMetadata

  public init(
    installId: UUID, text: String, screenshot: FeedbackScreenshot?, metadata: FeedbackMetadata
  ) {
    self.installId = installId.uuidString.lowercased()
    self.text = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(FeedbackLimits.textLength))
    self.screenshot = screenshot
    self.metadata = metadata
  }

  /// Whether there is anything to send.
  public var isEmpty: Bool { text.isEmpty }

  enum CodingKeys: String, CodingKey { case schemaVersion, installId, text, screenshot, metadata }
  public func encode(to encoder: any Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(schemaVersion, forKey: .schemaVersion)
    try c.encode(installId, forKey: .installId)
    try c.encode(text, forKey: .text)
    try c.encode(screenshot, forKey: .screenshot)
    try c.encode(metadata, forKey: .metadata)
  }

  static let elideScreenshot = CodingUserInfoKey(rawValue: "elideScreenshot")!

  public func body(elidingScreenshot: Bool = false) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    encoder.userInfo[Self.elideScreenshot] = elidingScreenshot
    return try encoder.encode(self)
  }

  /// The body as the user can read it: the screenshot is named, not spelled out in base64.
  public func preview() throws -> String {
    String(decoding: try body(elidingScreenshot: true), as: UTF8.self)
  }
}

public enum FeedbackError: Error, Equatable, Sendable {
  case notConfigured, offline, rateLimited, rejected

  public var message: String {
    switch self {
    case .notConfigured: "This build can't send feedback."
    case .offline, .rejected: "Couldn't send. Check your connection and try again."
    case .rateLimited: "You've sent a lot of feedback lately. Try again later."
    }
  }

  /// What a response status means. Nil is success.
  public static func from(status: Int) -> FeedbackError? {
    switch status {
    case 204: nil
    case 429: .rateLimited
    default: .rejected
    }
  }
}

/// Where a payload goes. The app sends over HTTPS; tests record.
public protocol FeedbackTransport: Sendable {
  func send(_ body: Data) async throws(FeedbackError)
}

public struct FeedbackSender: FeedbackTransport {
  public let endpoint: URL?
  public init(endpoint: URL?) { self.endpoint = endpoint }

  public func send(_ body: Data) async throws(FeedbackError) {
    guard let endpoint else { throw .notConfigured }
    var request = URLRequest(url: endpoint, timeoutInterval: 30)
    request.httpMethod = "POST"
    request.httpBody = body
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    // No cookies, no cache, no stored credentials.
    let session = URLSession(configuration: .ephemeral)
    defer { session.finishTasksAndInvalidate() }
    let response: URLResponse
    do { (_, response) = try await session.data(for: request) } catch { throw .offline }
    guard let status = (response as? HTTPURLResponse)?.statusCode else { throw .offline }
    if let failure = FeedbackError.from(status: status) { throw failure }
  }
}
