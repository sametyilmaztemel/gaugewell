import Foundation

struct Identity: Equatable { var name: String; var organization: String?; var accountID: String?; var plan: String? }

enum ClaudeClient {
    /// Prints the signed-in account. No token appears in it.
    static func identity(_ session: ToolSession) throws -> Identity {
        guard let output = session.run(["auth", "status", "--json"], timeout: 30)?.output,
              let status = (try? JSONSerialization.jsonObject(with: Data(output.utf8))) as? [String: Any] else {
            throw AccountError(message: "The Claude tool did not answer")
        }
        guard status["loggedIn"] as? Bool == true else { throw AccountError(message: "Sign-in needed", needsLogin: true) }
        // Claude Code keeps the profile beside its settings. The status command may leave it out.
        let profile = ProfileReader.object(session.folder + "/.claude.json")?["oauthAccount"] as? [String: Any]
        guard let email = ((status["email"] ?? profile?["emailAddress"]) as? String).flatMap(TranscriptParser.address) else {
            throw AccountError(message: "Claude did not report the account's email")
        }
        return Identity(name: email, organization: (status["orgName"] ?? profile?["organizationName"]) as? String,
                        accountID: profile?["accountUuid"] as? String, plan: (status["subscriptionType"] as? String)?.capitalized)
    }

    /// The tool's own usage request. It starts no conversation, so it spends no tokens.
    static func limits(_ session: ToolSession, now: Date = Date()) throws -> LimitReading {
        let answer = session.ask(["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                                  "--no-session-persistence", "--strict-mcp-config"],
                                 send: [["type": "control_request", "request_id": "usage", "request": ["subtype": "get_usage"]]], timeout: 45) {
            $0["type"] as? String == "control_response"
        }
        guard let response = answer?["response"] as? [String: Any], response["subtype"] as? String == "success",
              let body = response["response"] as? [String: Any] else { throw AccountError(message: "Could not read the limits") }
        return try parse(body, now: now)
    }

    static func parse(_ body: [String: Any], now: Date) throws -> LimitReading {
        guard body["subscription_type"] is String else { throw AccountError(message: "Sign-in needed", needsLogin: true) }
        guard let limits = body["rate_limits"] as? [String: Any] else { throw AccountError(message: "The limits cannot be read right now") }
        var reading = LimitReading(plan: (body["subscription_type"] as? String)?.capitalized, readAt: now)
        func add(_ id: String, _ title: String, _ value: Any?, _ duration: TimeInterval) {
            guard let value = value as? [String: Any], let used = (value["utilization"] as? NSNumber)?.doubleValue else { return }
            reading.windows.append(.init(id: id, title: title, window: UsageWindow(used: used, resetsAt: date(value["resets_at"]), duration: duration)))
        }
        let week: TimeInterval = 7 * 86_400
        add("five_hour", "5 hours", limits["five_hour"], 5 * 3600)
        add("seven_day", "Week", limits["seven_day"], week)
        add("seven_day_opus", "Opus week", limits["seven_day_opus"], week)
        add("seven_day_sonnet", "Sonnet week", limits["seven_day_sonnet"], week)
        for item in limits["model_scoped"] as? [[String: Any]] ?? [] {
            guard let name = item["display_name"] as? String else { continue }
            add("model_" + name, name, item, week)
        }
        // Newer versions list the same limits as rows.
        if reading.windows.isEmpty {
            for (index, item) in (limits["limits"] as? [[String: Any]] ?? []).enumerated() {
                guard let used = (item["percent"] as? NSNumber)?.doubleValue, let kind = item["kind"] as? String else { continue }
                let isSession = kind.contains("session") || kind.contains("five_hour")
                let title = isSession ? "5 hours" : ["weekly", "weekly_all", "seven_day"].contains(kind) ? "Week" : kind.replacingOccurrences(of: "_", with: " ")
                reading.windows.append(.init(id: "\(kind)_\(index)", title: title, window: UsageWindow(
                    used: used, resetsAt: date(item["resets_at"]), duration: isSession ? 5 * 3600 : week)))
            }
        }
        guard !reading.windows.isEmpty else { throw AccountError(message: "This account reports no limits") }
        return reading
    }

    static func date(_ value: Any?) -> Date? {
        if let seconds = (value as? NSNumber)?.doubleValue { return Date(timeIntervalSince1970: seconds) }
        guard let text = value as? String else { return nil }
        // Both "…Z" and "….123456+00:00" occur.
        let whole = text.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        return ISO8601DateFormatter().date(from: whole)
    }
}

enum CodexClient {
    private static func ask(_ session: ToolSession, _ method: String, _ parameters: [String: Any]?) throws -> [String: Any] {
        var request: [String: Any] = ["id": 2, "method": method]
        request["params"] = parameters
        let answer = session.ask(["app-server"], send: [
            ["id": 1, "method": "initialize", "params": ["clientInfo": ["name": "claude-manager", "version": "0.3.0"]]],
            ["method": "initialized"], request,
        ], timeout: 45) { ($0["id"] as? NSNumber)?.intValue == 2 }
        if let result = answer?["result"] as? [String: Any] { return result }
        let message = (answer?["error"] as? [String: Any])?["message"] as? String
        let signedOut = isSignedOut(message)
        throw AccountError(message: signedOut ? "Sign-in needed" : "Could not read the Codex limits", needsLogin: signedOut)
    }

    /// An expired or revoked sign-in is reported as an ordinary error.
    static func isSignedOut(_ message: String?) -> Bool {
        guard let message = message?.lowercased() else { return false }
        return ["authentication required", "could not be refreshed", "sign in again", "log in again", "401", "unauthorized"].contains { message.contains($0) }
    }

    static func identity(_ session: ToolSession) throws -> Identity {
        guard let account = try ask(session, "account/read", [:])["account"] as? [String: Any] else {
            throw AccountError(message: "Sign-in needed", needsLogin: true)
        }
        return Identity(name: (account["email"] as? String)?.lowercased() ?? "Codex", organization: account["workspaceName"] as? String,
                        plan: (account["planType"] as? String)?.capitalized)
    }

    static func limits(_ session: ToolSession, now: Date = Date()) throws -> LimitReading {
        try parse(ask(session, "account/rateLimits/read", nil), now: now)
    }

    static func parse(_ result: [String: Any], now: Date) throws -> LimitReading {
        guard let limits = result["rateLimits"] as? [String: Any] else { throw AccountError(message: "Could not read the Codex limits") }
        var reading = LimitReading(plan: (limits["planType"] as? String)?.capitalized, readAt: now)
        for key in ["primary", "secondary"] {
            guard let window = limits[key] as? [String: Any], let used = (window["usedPercent"] as? NSNumber)?.doubleValue else { continue }
            let duration = (window["windowDurationMins"] as? NSNumber).map { $0.doubleValue * 60 }
            reading.windows.append(.init(id: key, title: title(duration), window: UsageWindow(
                used: used, resetsAt: (window["resetsAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }, duration: duration)))
        }
        if let credits = limits["credits"] as? [String: Any], credits["hasCredits"] as? Bool == true,
           let balance = (credits["balance"] as? String).flatMap(Double.init) {
            reading.amounts.append(.init(id: "credits", title: "Credits", value: balance, currency: nil))
        }
        guard !reading.windows.isEmpty || !reading.amounts.isEmpty else { throw AccountError(message: "This account reports no limits") }
        return reading
    }

    private static func title(_ duration: TimeInterval?) -> String {
        guard let duration else { return "Limit" }
        switch duration / 3600 {
        case ..<24: return "\(Int((duration / 3600).rounded())) hours"
        case ..<167: return "\(Int((duration / 86_400).rounded())) days"
        case ..<169: return "Week"
        default: return "\(Int((duration / 86_400).rounded())) days"
        }
    }
}

/// Documented limit and balance endpoints that take the user's own API key.
enum KeyClient {
    static func limits(_ kind: ProviderKind, key: String, now: Date = Date()) async throws -> LimitReading {
        let address = switch kind {
        case .opencodeGo: "https://opencode.ai/inference/go/v1/usage"
        case .openrouter: "https://openrouter.ai/api/v1/key"
        default: "https://api.deepseek.com/user/balance"
        }
        var request = URLRequest(url: URL(string: address)!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let configuration = URLSessionConfiguration.ephemeral
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request) }
        catch { throw AccountError(message: "Could not reach \(kind.title)") }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if kind == .opencodeGo, status == 403 { throw AccountError(message: "This key has no OpenCode Go plan", needsLogin: true) }
        if status == 401 || status == 403 { throw AccountError(message: "The API key was rejected", needsLogin: true) }
        guard status == 200, let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw AccountError(message: "Could not read the answer from \(kind.title) (\(status))")
        }
        return try parse(kind, body, now: now)
    }

    static func parse(_ kind: ProviderKind, _ body: [String: Any], now: Date) throws -> LimitReading {
        if kind == .opencodeGo { return try parseGo(body, now: now) }
        var reading = LimitReading(readAt: now)
        if kind == .openrouter, let data = body["data"] as? [String: Any] {
            func add(_ key: String, _ title: String) {
                guard let value = (data[key] as? NSNumber)?.doubleValue else { return }
                reading.amounts.append(.init(id: key, title: title, value: value, currency: "USD"))
            }
            add("limit_remaining", "Left")
            add("usage_monthly", "Spent this month")
            if reading.amounts.isEmpty { add("usage", "Spent") }
        } else if kind == .deepseek {
            for item in body["balance_infos"] as? [[String: Any]] ?? [] {
                guard let currency = item["currency"] as? String, let total = (item["total_balance"] as? String).flatMap(Double.init) else { continue }
                reading.amounts.append(.init(id: currency, title: "Balance", value: total, currency: currency))
            }
        }
        guard !reading.amounts.isEmpty else { throw AccountError(message: "\(kind.title) reported no balance") }
        return reading
    }

    private static func parseGo(_ body: [String: Any], now: Date) throws -> LimitReading {
        var reading = LimitReading(readAt: now)
        for (key, title, duration) in [("rolling", "5 hours", 5 * 3600), ("weekly", "Week", 7 * 86_400), ("monthly", "Month", nil)] as [(String, String, TimeInterval?)] {
            guard let item = (body["usage"] as? [String: Any])?[key] as? [String: Any], let percent = (item["percent"] as? NSNumber)?.doubleValue else { continue }
            var resets = ClaudeClient.date(item["resetsAt"])
            // The 5 hours start with the first use. Until then the answer always names five hours from now.
            if key == "rolling", percent == 0, let date = resets, date.timeIntervalSince(now) > 5 * 3600 - 120 { resets = nil }
            let month = resets.flatMap { end in Calendar.current.date(byAdding: .month, value: -1, to: end).map(end.timeIntervalSince) }
            reading.windows.append(.init(id: key, title: title, window: UsageWindow(
                used: item["status"] as? String == "rate-limited" ? 100 : percent, resetsAt: resets, duration: duration ?? month)))
        }
        guard !reading.windows.isEmpty else { throw AccountError(message: "OpenCode Go reported no limits") }
        return reading
    }
}
