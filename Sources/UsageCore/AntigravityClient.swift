import Foundation
import CryptoKit
import Darwin

public struct AntigravityClient {
    public init() {}
    public func fetch(executableURL: URL) async throws -> ProviderSnapshot {
        let executable = try Self.executable(executableURL)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("aiub-agy-" + UUID().uuidString)
        do { try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false,
                                                     attributes: [.posixPermissions: 0o700]) }
        catch { throw ProviderFailure(.configuration, "Antigravity CLI private working directory could not be prepared.") }
        defer { try? FileManager.default.removeItem(at: scratch) }
        do {
            let environment = try Self.environment(directory: scratch)
            let version = try await CommandProbe.run(executable: executable, arguments: ["--version"],
                                                    environment: environment, directory: scratch, timeout: 3, maximum: 16_384)
            guard version.status == 0, let arguments = Self.usageArguments(version.stdout) else {
                throw ProviderFailure(.unsupported, "Antigravity requires agy 1.1.11 or newer with structured /usage reports. Update agy and select its executable.")
            }
            let output = try await CommandProbe.run(executable: executable, arguments: arguments,
                                                   environment: environment, directory: scratch, timeout: 90)
            guard output.status == 0 else {
                let text = String(decoding: output.stderr + output.stdout, as: UTF8.self).lowercased()
                if ["not signed in", "not logged in", "sign in", "unauthenticated", "authentication required"].contains(where: { text.contains($0) }) {
                    throw ProviderFailure(.authentication, "Antigravity sign-in is unavailable. Open agy in a terminal and sign in, then refresh here.")
                }
                throw ProviderFailure(.transport, "Antigravity CLI could not retrieve usage. Check agy /usage in a terminal; private command output was not displayed.")
            }
            let limits = try Self.limits(output.stdout)
            var reading = ProviderSnapshot(id: .antigravity, accountKey: UUID().uuidString,
                                    source: (arguments.first == "usage" ? "agy usage --json" : "agy /usage") + " · active CLI login; account identity not supplied",
                                    windows: limits.windows)
            reading.counts = limits.counts.isEmpty ? nil : limits.counts
            return reading
        } catch is CancellationError { throw CancellationError() }
        catch let failure as ProviderFailure { throw failure }
        catch { throw ProviderFailure(.configuration, "Antigravity CLI probe could not be prepared. No credential files were copied.") }
    }
    static func executable(_ url: URL) throws -> URL {
        guard url.isFileURL, url.path.hasPrefix("/"), !url.path.utf8.contains(0) else {
            throw ProviderFailure(.configuration, "Choose the Antigravity agy executable, normally ~/.local/bin/agy.")
        }
        let actual = url.resolvingSymlinksInPath()
        var info = stat()
        guard lstat(actual.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == getuid() || info.st_uid == 0, info.st_mode & 0o022 == 0,
              access(actual.path, X_OK) == 0 else {
            throw ProviderFailure(.configuration, "Antigravity agy was not found or is not a safe executable. Select its actual executable path; no Gemini CLI sign-in file is needed.")
        }
        return actual
    }
    static func environment(directory: URL) throws -> [String: String] {
        // agy owns its existing default login. No copied grants or injected API
        // credentials. An empty workdir avoids loading project instructions.
        let inherited = ProcessInfo.processInfo.environment
        let allowed: Set<String> = ["HOME", "USER", "LOGNAME", "PATH", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE",
            "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY", "http_proxy", "https_proxy", "all_proxy", "no_proxy",
            "SSL_CERT_FILE", "SSL_CERT_DIR", "GEMINI_CLI_HOME"]
        var result = inherited.filter { allowed.contains($0.key) }
        result["HOME"] = result["HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.path
        let guardBody = Data("#!/bin/sh\nexit 1\n".utf8)
        for name in ["open", "xdg-open"] {
            try PrivateFiles.write(guardBody, directory: directory, name: name)
            guard chmod(directory.appendingPathComponent(name).path, 0o700) == 0 else {
                throw ProviderFailure(.configuration, "Browser-launch protection could not be prepared; usage was not requested.")
            }
        }
        result["PATH"] = directory.path + ":" + (result["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
        result["BROWSER"] = directory.appendingPathComponent("open").path
        return result
    }
    static func supportsUsageReport(_ data: Data) -> Bool { usageArguments(data) != nil }
    static func usageArguments(_ data: Data) -> [String]? {
        guard data.count <= 256 else { return nil }
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = text.range(of: #"^(?:agy\s+(?:version\s+)?)?\d+\.\d+\.\d+$"#, options: .regularExpression) else { return nil }
        let numbers = text[match].split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard numbers.count == 3, !numbers.lexicographicallyPrecedes([1, 1, 11]) else { return nil }
        return numbers.lexicographicallyPrecedes([1, 5, 22])
            ? ["-p", "/usage", "--output-format", "json"] : ["usage", "--json"]
    }
    static func windows(_ data: Data) throws -> [QuotaWindow] {
        try limits(data).windows
    }
    static func limits(_ data: Data) throws -> (windows: [QuotaWindow], counts: [QuotaCount]) {
        guard data.count <= 1_048_576,
              let report = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], report["error"] == nil else {
            throw ProviderFailure(.malformed, "Antigravity did not return a structured usage report.")
        }
        let payload: [String: Any]
        if report["status"] != nil || report["command"] != nil {
            guard report["status"] as? String == "SUCCESS",
                  let command = report["command"] as? [String: Any], command["name"] as? String == "usage",
                  let body = command["data"] as? [String: Any] else {
                throw ProviderFailure(.malformed, "Antigravity did not return a successful usage report.")
            }
            payload = body
        } else {
            // Direct CLI summaries are structured data, never text from a model response.
            if let code = report["code"], QuotaDetails.integer(code, range: 0...0) == nil {
                throw ProviderFailure(.malformed, "Antigravity reported an unsuccessful usage summary.")
            }
            payload = report["response"] as? [String: Any] ?? report["summary"] as? [String: Any] ?? report
        }
        guard let groups = payload["groups"] as? [Any] else {
            throw ProviderFailure(.malformed, "Antigravity did not report quota groups.")
        }
        func field(_ object: [String: Any], _ snake: String, _ camel: String) -> Any? { object[snake] ?? object[camel] }
        func identity(_ value: Any?) -> String? {
            guard let raw = value as? String, raw.utf8.count <= 256,
                  let clean = QuotaDetails.text(raw, maximum: 256),
                  clean == raw.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
            return clean
        }
        var result: [QuotaWindow] = []
        var amounts: [QuotaCount] = []
        for row in groups.prefix(32) {
            guard let group = row as? [String: Any],
                  let groupID = identity(field(group, "group_id", "groupId")
                    ?? field(group, "display_name", "displayName") ?? group["name"]) else { continue }
            let groupName = QuotaDetails.text(field(group, "display_name", "displayName") ?? group["name"], maximum: 80) ?? "Quota"
            for row in ((group["buckets"] as? [Any]) ?? []).prefix(32) {
                guard let bucket = row as? [String: Any],
                      let bucketID = identity(field(bucket, "bucket_id", "bucketId") ?? bucket["id"]
                        ?? field(bucket, "display_name", "displayName") ?? bucket["name"]) else { continue }
                if let disabled = bucket["disabled"] {
                    guard let value = disabled as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID(), !value.boolValue else { continue }
                }
                let remaining = bucket["remaining"] as? [String: Any] ?? [:]
                let oneof = ["remainingFraction", "remaining_fraction"].contains(remaining["case"] as? String ?? "") ? remaining["value"] : nil
                let countCase = ["remainingCount", "remaining_count"].contains(remaining["case"] as? String ?? "")
                let rawCount = field(bucket, "remaining_count", "remainingCount")
                    ?? field(remaining, "remaining_count", "remainingCount") ?? (countCase ? remaining["value"] : nil)
                let rawFraction = field(bucket, "remaining_fraction", "remainingFraction")
                    ?? field(remaining, "remaining_fraction", "remainingFraction") ?? oneof
                let name = QuotaDetails.text(field(bucket, "display_name", "displayName") ?? bucket["name"], maximum: 80) ?? "Limit"
                let cadence = ((bucket["window"] as? String ?? "") + " " + name).lowercased()
                let duration = cadence.contains("week") ? 10080 : (cadence.contains("hour") && (cadence.contains("five") || cadence.contains("5"))) ? 300 : nil
                let rawReset = field(bucket, "reset_time", "resetTime") as? String
                let formatter = ISO8601DateFormatter(); formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                let reset = rawReset.flatMap { formatter.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) }
                let identityData = try JSONEncoder().encode([groupID, bucketID])
                let digest = SHA256.hash(data: identityData).prefix(12).map { String(format: "%02x", $0) }.joined()
                let id = "antigravity-" + digest
                let label = groupName + " · " + name
                if let fraction = QuotaDetails.number(rawFraction), (0...1).contains(fraction) {
                    result.append(QuotaWindow(id: id, label: label, usedPercent: (1 - fraction) * 100,
                                              resetsAt: reset, durationMinutes: duration))
                } else if rawFraction == nil, let count = remainingCount(rawCount) {
                    amounts.append(QuotaCount(id: id, label: label, remaining: count, resetsAt: reset))
                }
            }
        }
        // Stable reported IDs (or exact names) survive insertion/reordering. An
        // ambiguous duplicate must not make a pin silently follow another pool.
        let counts = Dictionary(grouping: result.map(\.id) + amounts.map(\.id), by: { $0 }).mapValues(\.count)
        result.removeAll { counts[$0.id] != 1 }
        amounts.removeAll { counts[$0.id] != 1 }
        guard !result.isEmpty || !amounts.isEmpty else { throw ProviderFailure(.unsupported, "Antigravity returned no measured, enabled quota limits. No allowance was assumed to be full or empty.") }
        return (result, amounts)
    }

    private static func remainingCount(_ value: Any?) -> Int? {
        // Protobuf JSON can encode integer counts as decimal strings.
        if let digits = value as? String, digits.utf8.count <= 19,
           digits.utf8.allSatisfy({ (48...57).contains($0) }) { return Int(digits) }
        return QuotaDetails.integer(value, range: 0...9_007_199_254_740_991)
    }
}
