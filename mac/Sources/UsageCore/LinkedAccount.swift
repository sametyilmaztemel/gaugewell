import Foundation

public struct UsageWindow: Codable, Equatable, Sendable {
    public var used: Double
    public var resetsAt: Date?
    public var duration: TimeInterval?
    public var remaining: Double { min(max(100 - used, 0), 100) }
}

public enum ProviderKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case claude, codex, opencodeGo, openrouter, deepseek
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .opencodeGo: "OpenCode Go"
        case .openrouter: "OpenRouter"
        case .deepseek: "DeepSeek"
        }
    }
    /// Signs in with an API key instead of a browser.
    public var usesKey: Bool { self != .claude && self != .codex }
}

public struct LimitReading: Codable, Equatable, Sendable {
    public struct Window: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var title: String
        public var window: UsageWindow
    }
    public struct Amount: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var title: String
        public var value: Double
        public var currency: String?
    }
    public var windows: [Window] = []
    public var amounts: [Amount] = []
    public var plan: String?
    public var readAt: Date

    /// A window that has reset since the reading says nothing about now.
    public func current(at now: Date = Date()) -> [Window] {
        windows.filter { ($0.window.resetsAt ?? readAt.addingTimeInterval($0.window.duration ?? .infinity)) > now }
    }
}

/// An account signed in inside this app. Holds no credential.
public struct LinkedAccount: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var kind: ProviderKind
    public var name: String
    public var organization: String?
    /// Claude's account id, which links usage that carries no email.
    public var accountID: String?
    public var reading: LimitReading?
    public var error: String?
    public var needsLogin = false
    public var failures = 0
    public var nextRead = Date.distantPast
    /// Never signed in here.
    var isPlaceholder: Bool { needsLogin && reading == nil && organization == nil && accountID == nil }
}

public struct AccountError: LocalizedError, Equatable {
    public var message: String
    public var needsLogin = false
    public var errorDescription: String? { message }
}
