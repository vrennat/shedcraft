import Foundation

public enum Feature: String, Sendable { case playback, loop, export }
@MainActor public protocol TelemetryClient {
  func record(_ feature: Feature, installation: UUID)
  func stopAndDiscard()
  var pendingPayloads: [Data] { get }
}
@MainActor public struct NoTelemetry: TelemetryClient {
  public init() {}
  public func record(_ feature: Feature, installation: UUID) {}
  public func stopAndDiscard() {}
  public var pendingPayloads: [Data] { [] }
}
@MainActor public final class Diagnostics {
  private let client: any TelemetryClient
  private let defaults: UserDefaults
  public init(client: any TelemetryClient = NoTelemetry(), defaults: UserDefaults = .standard) {
    self.client = client
    self.defaults = defaults
    defaults.register(defaults: ["diagnostics.enabled": true])
  }
  public var enabled: Bool {
    get { defaults.bool(forKey: "diagnostics.enabled") }
    set {
      defaults.set(newValue, forKey: "diagnostics.enabled")
      if !newValue { client.stopAndDiscard() }
    }
  }
  public var installation: UUID {
    if let text = defaults.string(forKey: "diagnostics.id"), let id = UUID(uuidString: text) {
      return id
    }
    let id = UUID()
    defaults.set(id.uuidString, forKey: "diagnostics.id")
    return id
  }
  public func rotate() {
    client.stopAndDiscard()
    defaults.removeObject(forKey: "diagnostics.id")
  }
  public func use(_ feature: Feature) {
    if enabled { client.record(feature, installation: installation) }
  }
  public var pending: [Data] { client.pendingPayloads }
}
