// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Matisse Lurie-Giner
// Part of Mantel, a fork of Vorssaint (github.com/vorssaint/vorssaint-utils).

import Foundation

/// Claude Code's limits as the limit-pace mod saves them, and the pick
/// between them and the Claude app's.
enum ClaudeCodeLimitsTests {
    typealias Limits = ClaudeCodeLimits

    static func run(_ suite: TestSuite) {
        parsing(suite)
        aging(suite)
        choosing(suite)
        reader(suite)
    }

    private static let at = { (time: String) in AgentTimestamp.parse(time)! }

    private static func file(_ limits: [[String: Any]], version: Any = 1,
                             observed: String = "2026-12-19T00:33:37.783Z") -> Data {
        (try? JSONSerialization.data(withJSONObject: ["version": version, "observedAt": observed,
                                                      "limits": limits])) ?? Data()
    }

    private static let sample: [[String: Any]] = [
        ["kind": "five_hour", "percentUsed": 5, "resetsAt": "2026-12-19T05:00:00.000Z"],
        ["kind": "seven_day", "percentUsed": 62, "resetsAt": "2026-12-24T13:00:00.000Z"]]

    private static func parsing(_ suite: TestSuite) {
        let reading = Limits.reading(from: file(sample))
        suite.expect(reading?.observedAt == at("2026-12-19T00:33:37.783Z")
                        && reading?.windows.map(\.id) == ["claude.fh", "claude.sd"]
                        && reading?.windows.map(\.kind) == [.session, .weekly]
                        && reading?.windows.map(\.usedPercent) == [5, 62]
                        && reading?.windows.map(\.resetsAt) == [at("2026-12-19T05:00:00Z"), at("2026-12-24T13:00:00Z")],
                     "the mod's file reads as a five-hour and a weekly window with their renewals")
        let mixed = Limits.reading(from: file(sample + [
            ["kind": "seven_day_opus", "percentUsed": 40, "resetsAt": "2026-12-24T13:00:00.000Z"],
            ["kind": "spend_limit", "percentUsed": 10, "resetsAt": NSNull()],
            ["kind": "five_hour", "percentUsed": 99, "resetsAt": "2026-12-19T05:00:00.000Z"],
            ["kind": "seven_day", "percentUsed": true, "resetsAt": NSNull()]]))
        suite.expect(mixed?.windows.map(\.usedPercent) == [5, 62],
                     "unknown kinds, repeats and a true for a percentage are left out")
        let clamped = Limits.reading(from: file([["kind": "seven_day", "percentUsed": 104.5, "resetsAt": NSNull()]],
                                                observed: "2026-12-19T00:33:37Z"))
        suite.expect(clamped?.windows.first?.usedPercent == 100 && clamped?.windows.first?.resetsAt == nil
                        && clamped?.observedAt == at("2026-12-19T00:33:37Z"),
                     "a percentage stays within 0 to 100, a null renewal is kept as unknown, whole seconds read too")
        suite.expect(Limits.reading(from: file(sample, version: 2)) == nil
                        && Limits.reading(from: file(sample, version: true)) == nil
                        && Limits.reading(from: file(sample, observed: "yesterday")) == nil
                        && Limits.reading(from: Data("[]".utf8)) == nil
                        && Limits.reading(from: Data("{\"version\":1,".utf8)) == nil,
                     "another version, a bad time or a broken file is not read")
    }

    private static func aging(_ suite: TestSuite) {
        guard let reading = Limits.reading(from: file(sample)) else {
            suite.expect(false, "the sample reads")
            return
        }
        let idle = Limits.limits(from: reading, now: at("2026-12-19T04:30:00Z"))
        suite.expect(idle?.source == .claudeCode && idle?.provider == .claude
                        && idle?.windows.map { AgentLimitSupport.current($0, at: at("2026-12-19T04:30:00Z")).usedPercent }
                            == [5, 62],
                     "a four-hour-old reading with nothing renewed shows its figures as they are")
        let later = at("2026-12-20T09:00:00Z")
        let renewed = Limits.limits(from: reading, now: later)?.windows.map { AgentLimitSupport.current($0, at: later) }
        suite.expect(renewed?.map(\.usedPercent) == [0, 62] && renewed?.first?.resetsAt == nil,
                     "once the five-hour window renews it reads 0%, never the old figure; the week stays")
        suite.expect(Limits.limits(from: reading, now: at("2026-12-25T09:00:00Z"))?.windows
                        .map { AgentLimitSupport.current($0, at: at("2026-12-25T09:00:00Z")).usedPercent } == [0, 0]
                        && Limits.limits(from: reading, now: at("2026-12-25T09:00:00Z")) != nil,
                     "after the weekly renewal both windows read 0%")
        suite.expect(Limits.limits(from: reading, now: at("2026-12-27T00:00:00Z")) == nil
                        && Limits.limits(from: reading, now: at("2026-12-19T00:20:00Z")) == nil,
                     "a reading a week old, or from well ahead of the clock, is not used")
        let open = Limits.reading(from: file([["kind": "five_hour", "percentUsed": 30, "resetsAt": NSNull()],
                                              ["kind": "seven_day", "percentUsed": 50, "resetsAt": NSNull()]]))!
        suite.expect(Limits.limits(from: open, now: at("2026-12-19T03:00:00Z"))?.windows.map(\.kind) == [.session, .weekly]
                        && Limits.limits(from: open, now: at("2026-12-19T06:00:00Z"))?.windows.map(\.kind) == [.weekly]
                        && Limits.limits(from: open, now: at("2026-12-26T01:00:00Z")) == nil,
                     "a window with no renewal time is dropped once it may have renewed")
    }

    private static func choosing(_ suite: TestSuite) {
        let week = { (used: Double) in
            AgentLimitWindow(id: "claude.sd", kind: .weekly, minutes: 10_080, scope: nil, usedPercent: used,
                             resetsAt: at("2026-12-24T13:00:00Z"))
        }
        // What happened: the Claude app stopped saving on 17 December at 17%.
        let app = AgentLimits(provider: .claude, windows: [week(17)], observedAt: at("2026-12-17T18:00:00Z"),
                              source: .claudeApp)
        let code = AgentLimits(provider: .claude, windows: [week(62)], observedAt: at("2026-12-19T00:33:37Z"),
                               source: .claudeCode)
        let newerApp = AgentLimits(provider: .claude, windows: [week(63)], observedAt: at("2026-12-19T01:00:00Z"),
                                   source: .claudeApp)
        let tied = AgentLimits(provider: .claude, windows: [week(61)], observedAt: code.observedAt, source: .claudeApp)
        suite.expect(Limits.newer(code, app) == code && Limits.newer(code, newerApp) == newerApp,
                     "the fresher reading wins: Claude Code's 62% over the app's two-day-old 17%")
        suite.expect(Limits.newer(code, tied) == code && Limits.newer(nil, app) == app
                        && Limits.newer(code, nil) == code && Limits.newer(nil, nil) == nil,
                     "a tie goes to Claude Code, and either source alone is used")
    }

    private static func reader(_ suite: TestSuite) {
        let manager = FileManager.default
        let home = manager.temporaryDirectory.appending(path: "mantel-claude-code-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: home) }
        let url = Limits.fileURL(home: home)
        let now = at("2026-12-19T01:00:00Z")
        var reader = Limits.File()
        suite.expect(reader.limits(home: home, now: now) == nil, "no file, no limits")
        try? manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? file(sample).write(to: url)
        try? manager.setAttributes([.modificationDate: at("2026-12-19T00:33:38Z")], ofItemAtPath: url.path)
        suite.expect(reader.limits(home: home, now: now)?.windows.map(\.usedPercent) == [5, 62],
                     "the file under ~/.claude/limit-pace is read once it appears")
        // Same modification date: the cached reading stands, the file is not read again.
        try? file([["kind": "seven_day", "percentUsed": 70, "resetsAt": "2026-12-24T13:00:00.000Z"]]).write(to: url)
        try? manager.setAttributes([.modificationDate: at("2026-12-19T00:33:38Z")], ofItemAtPath: url.path)
        suite.expect(reader.limits(home: home, now: now)?.windows.map(\.usedPercent) == [5, 62],
                     "an unchanged modification date reuses the last reading")
        try? manager.setAttributes([.modificationDate: at("2026-12-19T00:50:00Z")], ofItemAtPath: url.path)
        suite.expect(reader.limits(home: home, now: now)?.windows.map(\.usedPercent) == [70],
                     "a new modification date rereads the file")
        try? manager.removeItem(at: url)
        suite.expect(reader.limits(home: home, now: now) == nil, "a removed file clears the limits")
    }
}
