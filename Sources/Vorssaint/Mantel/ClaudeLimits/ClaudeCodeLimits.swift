// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Matisse Lurie-Giner
// Part of Mantel, a fork of Vorssaint (github.com/vorssaint/vorssaint-utils).

import Foundation

/// Plan limits as Claude Code itself sees them, saved after each reply by
/// Matisse's limit-pace mod. Claude Code reads them from the API, so they are
/// exact at `observedAt`. The file is only rewritten while replies come in:
/// an old reading stays right until a window renews, and a renewed window
/// reads as 0% through `AgentLimitSupport.current`.
enum ClaudeCodeLimits {
    private static let maximumSize = 64 << 10

    static func fileURL(home: URL) -> URL {
        home.appending(path: ".claude/limit-pace/limits.json", directoryHint: .notDirectory)
    }

    struct Reading: Equatable {
        let observedAt: Date
        let windows: [AgentLimitWindow]
    }

    /// Only the kinds Claude Code is known to send; per-model and spend
    /// windows are left out until their names are confirmed. Same ids as the
    /// Claude app's reader, so a warning carries over when the source changes.
    private static let kinds: [String: (id: String, kind: AgentLimitWindow.Kind, minutes: Int)] = [
        "five_hour": ("claude.fh", .session, 300), "seven_day": ("claude.sd", .weekly, 10_080)]

    /// Nil for a file this reader does not know.
    static func reading(from data: Data) -> Reading? {
        guard data.count <= maximumSize,
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              number(json["version"]) == 1,
              let observed = (json["observedAt"] as? String).flatMap(date),
              let entries = json["limits"] as? [[String: Any]] else { return nil }
        var windows: [AgentLimitWindow] = []
        for entry in entries {
            guard let name = entry["kind"] as? String, let known = kinds[name],
                  let used = number(entry["percentUsed"]),
                  !windows.contains(where: { $0.id == known.id }) else { continue }
            windows.append(AgentLimitWindow(id: known.id, kind: known.kind, minutes: known.minutes, scope: nil,
                                            usedPercent: min(100, max(0, used)),
                                            resetsAt: (entry["resetsAt"] as? String).flatMap(date)))
        }
        return Reading(observedAt: observed, windows: windows)
    }

    /// The reading placed at `now`. A window past its renewal is kept and
    /// reads as 0%; one with no renewal time is dropped once it may have renewed.
    static func limits(from reading: Reading, now: Date) -> AgentLimits? {
        let age = now.timeIntervalSince(reading.observedAt)
        guard age > -300, age < 7 * 86_400 else { return nil }
        let windows = reading.windows.filter { $0.resetsAt != nil || age < TimeInterval($0.minutes ?? 0) * 60 }
        guard !windows.isEmpty else { return nil }
        return AgentLimits(provider: .claude, windows: windows, observedAt: reading.observedAt, source: .claudeCode)
    }

    /// The fresher of Claude Code's reading and the Claude app's; Claude
    /// Code's on a tie, since it comes straight from the API.
    static func newer(_ code: AgentLimits?, _ app: AgentLimits?) -> AgentLimits? {
        guard let code, let app else { return code ?? app }
        return app.observedAt > code.observedAt ? app : code
    }

    /// Rereads the file only when its modification date moves: one stat per
    /// tick of the usage reader, no watcher of its own.
    struct File {
        private var modified: Date?
        private var reading: Reading?

        mutating func limits(home: URL, now: Date) -> AgentLimits? {
            let url = ClaudeCodeLimits.fileURL(home: home)
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if modified != self.modified {
                self.modified = modified
                reading = modified == nil ? nil : (try? Data(contentsOf: url)).flatMap(ClaudeCodeLimits.reading)
            }
            return reading.flatMap { ClaudeCodeLimits.limits(from: $0, now: now) }
        }
    }

    private static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite else { return nil }
        return number.doubleValue
    }

    private static func date(_ text: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }
}
