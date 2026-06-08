import XCTest
@testable import TmuxMobile

final class ModelTests: XCTestCase {

    func testTmuxSessionDecodingMinimal() throws {
        let json = """
        {"id":2,"name":"work","attached":true,"windows":3}
        """
        let data = json.data(using: .utf8)!
        let s = try JSONDecoder().decode(TmuxSession.self, from: data)
        XCTAssertEqual(s.id, 2)
        XCTAssertEqual(s.name, "work")
        XCTAssertTrue(s.attached)
        XCTAssertEqual(s.windows, 3)
    }

    func testTmuxSessionsArrayRoundtrip() throws {
        let original = [
            TmuxSession(id: 0, name: "a", attached: false, windows: 1),
            TmuxSession(id: 5, name: "b", attached: true, windows: 2),
        ]
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode([TmuxSession].self, from: data)
        XCTAssertEqual(decoded, original)
    }

    func testTmuxSessionPaneBorderTitleFallsBackSafely() throws {
        let titled = TmuxSession(
            id: 1,
            name: "infra",
            attached: false,
            windows: 1,
            activePaneIndex: 2,
            activePaneTitle: "infra",
            activePaneCommand: "zsh"
        )
        XCTAssertEqual(titled.paneBorderTitle, "[2] infra")
        XCTAssertFalse(titled.activePaneShowsActivity)

        let commandFallback = TmuxSession(
            id: 2,
            name: "shell",
            attached: false,
            windows: 1,
            activePaneIndex: 1,
            activePaneTitle: "",
            activePaneCommand: "bash"
        )
        XCTAssertEqual(commandFallback.paneBorderTitle, "[1] bash")

        let legacy = TmuxSession(id: 3, name: "legacy", attached: false, windows: 1)
        XCTAssertEqual(legacy.paneBorderTitle, "legacy")
    }

    func testShellSingleQuoteSimple() {
        XCTAssertEqual(shellSingleQuote("yes"), "'yes'")
    }

    func testShellSingleQuoteWithSpaces() {
        XCTAssertEqual(shellSingleQuote("hello world"), "'hello world'")
    }

    func testShellSingleQuoteWithSingleQuote() {
        XCTAssertEqual(shellSingleQuote("don't"), "'don'\\''t'")
    }

    func testShellSingleQuoteWithMultipleSingleQuotes() {
        XCTAssertEqual(
            shellSingleQuote("it's a 'test'"),
            "'it'\\''s a '\\''test'\\'''"
        )
    }

    func testShellSingleQuoteWithDangerousCharacters() {
        let dangerous = "$(rm -rf /); echo `id`; \"hello\""
        let quoted = shellSingleQuote(dangerous)
        XCTAssertTrue(quoted.hasPrefix("'"))
        XCTAssertTrue(quoted.hasSuffix("'"))
        XCTAssertFalse(quoted.contains("''"))
    }

    func testConnectionConfigUsable() {
        var c = ConnectionConfig.defaults
        XCTAssertFalse(c.isUsable)
        c.host = "example.com"
        XCTAssertFalse(c.isUsable)
        c.username = "ant"
        XCTAssertTrue(c.isUsable)
        c.port = 0
        XCTAssertFalse(c.isUsable)
        c.port = 70_000
        XCTAssertFalse(c.isUsable)
    }

    func testConnectionConfigDecodeIgnoresUnknownFields() throws {
        // Older saved configs may still have `inputBarMode` in their JSON.
        // JSONDecoder ignores unknown keys by default — verify a known good
        // config still loads cleanly with that legacy field present.
        let json = """
        {"host":"x","port":22,"username":"u","historyTail":2000,
         "speechLocale":"en-US","autoScrollToBottom":false,
         "inputBarMode":{"kind":"docked"}}
        """
        let data = json.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(ConnectionConfig.self, from: data)
        XCTAssertEqual(decoded.host, "x")
        XCTAssertEqual(decoded.port, 22)
    }

    // MARK: - TerminalMode

    func testTerminalModeTmuxAttachEqualityBySessionId() {
        XCTAssertEqual(TerminalMode.tmuxAttach(sessionId: 3), TerminalMode.tmuxAttach(sessionId: 3))
        XCTAssertNotEqual(TerminalMode.tmuxAttach(sessionId: 3), TerminalMode.tmuxAttach(sessionId: 4))
    }

    func testTerminalModeDirectShellEqualityByCwd() {
        XCTAssertEqual(TerminalMode.directShell(initialCwd: nil), TerminalMode.directShell(initialCwd: nil))
        XCTAssertEqual(TerminalMode.directShell(initialCwd: "/tmp"), TerminalMode.directShell(initialCwd: "/tmp"))
        XCTAssertNotEqual(TerminalMode.directShell(initialCwd: nil), TerminalMode.directShell(initialCwd: "/tmp"))
    }

    func testTerminalModeTmuxAndDirectAreNeverEqual() {
        XCTAssertNotEqual(TerminalMode.tmuxAttach(sessionId: 0), TerminalMode.directShell(initialCwd: nil))
    }

    func testDefaultInputBarKeysIncludesEnter() {
        let defaults = ConnectionConfig.defaultInputBarKeys
        let enterKey = defaults.first(where: { $0.label == "Enter" })
        XCTAssertNotNil(enterKey, "Enter should be in default special keys")
        XCTAssertEqual(enterKey?.bytes, [0x0D], "Enter byte should be 0x0D (CR)")
    }

    func testConnectionConfigDecoderHandlesMissingGridFields() throws {
        let json = """
        {"host":"h","port":22,"username":"u","historyTail":2000,
         "speechLocale":"en-US","autoScrollToBottom":false,
         "maxWarmSessions":3,"inputBarKeys":[]}
        """
        let data = json.data(using: .utf8)!
        let config = try JSONDecoder().decode(ConnectionConfig.self, from: data)
        // Legacy grid preferences still decode for older UserDefaults.
        XCTAssertEqual(config.gridColumns, ConnectionConfig.autoGridColumns)
        XCTAssertEqual(config.cardOrder, [])
    }

    func testConnectionConfigGridColumnLabelsPreserveAutoMode() {
        var config = ConnectionConfig.defaults

        config.gridColumns = ConnectionConfig.autoGridColumns
        XCTAssertEqual(config.normalizedGridColumns, ConnectionConfig.autoGridColumns)
        XCTAssertEqual(config.gridColumnsDisplayValue, "Auto")
        XCTAssertEqual(config.gridColumnsSummary, "Auto columns")

        config.gridColumns = 3
        XCTAssertEqual(config.normalizedGridColumns, 3)
        XCTAssertEqual(config.gridColumnsDisplayValue, "3")
        XCTAssertEqual(config.gridColumnsSummary, "3 columns")
    }

    func testConnectionConfigGridColumnNormalizationTreatsOutOfRangeAsAuto() {
        XCTAssertEqual(
            ConnectionConfig.normalizedGridColumns(ConnectionConfig.autoGridColumns),
            ConnectionConfig.autoGridColumns
        )
        XCTAssertEqual(ConnectionConfig.normalizedGridColumns(ConnectionConfig.minGridColumns), 2)
        XCTAssertEqual(ConnectionConfig.normalizedGridColumns(ConnectionConfig.maxGridColumns), 6)
        XCTAssertEqual(
            ConnectionConfig.normalizedGridColumns(1),
            ConnectionConfig.autoGridColumns,
            "Out-of-range saved values should fall back to Auto to preserve the existing adaptive grid look"
        )
        XCTAssertEqual(ConnectionConfig.normalizedGridColumns(99), ConnectionConfig.autoGridColumns)
    }

    func testConnectionConfigDecodesOutOfRangeGridColumnsAsAuto() throws {
        let json = """
        {"host":"h","port":22,"username":"u","historyTail":2000,
         "speechLocale":"en-US","autoScrollToBottom":false,
         "maxWarmSessions":3,"inputBarKeys":[],"gridColumns":99}
        """
        let data = json.data(using: .utf8)!
        let config = try JSONDecoder().decode(ConnectionConfig.self, from: data)

        XCTAssertEqual(config.gridColumns, ConnectionConfig.autoGridColumns)
        XCTAssertEqual(config.gridColumnsSummary, "Auto columns")
    }

    func testConnectionConfigInitializerNormalizesOutOfRangeGridColumnsAsAuto() {
        let config = ConnectionConfig(
            host: "h",
            port: 22,
            username: "u",
            historyTail: 2000,
            speechLocale: "en-US",
            autoScrollToBottom: false,
            maxWarmSessions: 3,
            inputBarKeys: [],
            gridColumns: 99,
            cardOrder: [],
            recentBrowserPaths: [],
            gridMirrorRefreshMs: 500,
            homeLayout: "grid"
        )

        XCTAssertEqual(config.gridColumns, ConnectionConfig.autoGridColumns)
        XCTAssertEqual(config.gridColumnsDisplayValue, "Auto")
    }

    func testConnectionConfigNormalizesHomeLayoutToList() throws {
        XCTAssertEqual(ConnectionConfig.normalizedHomeLayout("grid"), ConnectionConfig.listHomeLayout)
        XCTAssertEqual(ConnectionConfig.normalizedHomeLayout("list"), ConnectionConfig.listHomeLayout)
        XCTAssertEqual(ConnectionConfig.normalizedHomeLayout(" Grid "), ConnectionConfig.listHomeLayout)
        XCTAssertEqual(ConnectionConfig.normalizedHomeLayout("LIST\n"), ConnectionConfig.listHomeLayout)
        XCTAssertEqual(
            ConnectionConfig.normalizedHomeLayout("bad-layout"),
            ConnectionConfig.listHomeLayout,
            "Legacy and unknown layout tokens should converge on the list-only home surface"
        )

        let json = """
        {"host":"h","port":22,"username":"u","historyTail":2000,
         "speechLocale":"en-US","autoScrollToBottom":false,
         "maxWarmSessions":3,"inputBarKeys":[],"homeLayout":"bad-layout"}
        """
        let decoded = try JSONDecoder().decode(
            ConnectionConfig.self,
            from: json.data(using: .utf8)!
        )

        XCTAssertEqual(decoded.homeLayout, ConnectionConfig.listHomeLayout)

        let initialized = ConnectionConfig(
            host: "h",
            port: 22,
            username: "u",
            historyTail: 2000,
            speechLocale: "en-US",
            autoScrollToBottom: false,
            maxWarmSessions: 3,
            inputBarKeys: [],
            gridColumns: ConnectionConfig.autoGridColumns,
            cardOrder: [],
            recentBrowserPaths: [],
            gridMirrorRefreshMs: 500,
            homeLayout: "bad-layout"
        )

        XCTAssertEqual(initialized.homeLayout, ConnectionConfig.listHomeLayout)
    }

    func testConnectionConfigDecodesMissingSessionRefreshOverridesAsEmpty() throws {
        let json = """
        {"host":"h","port":22,"username":"u","historyTail":2000,
         "speechLocale":"en-US","autoScrollToBottom":false,
         "maxWarmSessions":3,"inputBarKeys":[],"gridMirrorRefreshMs":750}
        """
        let data = json.data(using: .utf8)!
        let config = try JSONDecoder().decode(ConnectionConfig.self, from: data)

        XCTAssertEqual(config.sessionRefreshMs, [:])
        XCTAssertEqual(config.refreshIntervalMs(for: .tmux(42)), 750)
    }

    func testConnectionConfigListRefreshDefaultsUseOneSecondCadence() {
        XCTAssertEqual(ConnectionConfig.minListRefreshMs, 100)
        XCTAssertEqual(ConnectionConfig.defaults.listRefreshMs, 1_000)
        XCTAssertEqual(ConnectionConfig.defaults.effectiveListRefreshMs, 1_000)
    }

    func testConnectionConfigClampsListRefreshSetting() throws {
        let json = """
        {"host":"h","port":22,"username":"u","historyTail":2000,
         "speechLocale":"en-US","autoScrollToBottom":false,
         "maxWarmSessions":3,"inputBarKeys":[],
         "listRefreshMs":1}
        """
        let decoded = try JSONDecoder().decode(
            ConnectionConfig.self,
            from: json.data(using: .utf8)!
        )

        XCTAssertEqual(decoded.listRefreshMs, ConnectionConfig.minListRefreshMs)

        var mutated = ConnectionConfig.defaults
        mutated.listRefreshMs = 999_999

        XCTAssertEqual(mutated.effectiveListRefreshMs, ConnectionConfig.maxSessionRefreshMs)
    }

    func testSessionListPollingPolicyUsesConfiguredIntervalOnly() {
        var config = ConnectionConfig.defaults
        config.listRefreshMs = 750

        XCTAssertEqual(
            SessionListPollingPolicy.nextIntervalMs(config: config),
            750
        )

        config.listRefreshMs = 2_000
        XCTAssertEqual(
            SessionListPollingPolicy.nextIntervalMs(config: config),
            2_000
        )

        config.listRefreshMs = 1
        XCTAssertEqual(
            SessionListPollingPolicy.nextIntervalMs(config: config),
            ConnectionConfig.minListRefreshMs
        )
    }

    func testSessionListPollingPolicyTreatsPaneMetadataChangeAsActivity() {
        let previous = [
            TmuxSession(
                id: 1,
                name: "infra",
                attached: false,
                windows: 1,
                activePaneIndex: 1,
                activePaneTitle: "infra",
                activePaneCommand: "zsh"
            )
        ]
        let running = [
            TmuxSession(
                id: 1,
                name: "infra",
                attached: false,
                windows: 1,
                activePaneIndex: 1,
                activePaneTitle: "⠏ infra",
                activePaneCommand: "codex"
            )
        ]

        XCTAssertFalse(SessionListPollingPolicy.didChange(previous: previous, next: previous))
        XCTAssertTrue(SessionListPollingPolicy.didChange(previous: previous, next: running))
    }

    func testConnectionConfigNormalizesWarmSessionCountToSafeRange() throws {
        XCTAssertEqual(ConnectionConfig.normalizedWarmSessionCount(-5), ConnectionConfig.minWarmSessionCount)
        XCTAssertEqual(ConnectionConfig.normalizedWarmSessionCount(0), 0)
        XCTAssertEqual(ConnectionConfig.normalizedWarmSessionCount(3), 3)
        XCTAssertEqual(ConnectionConfig.normalizedWarmSessionCount(99), ConnectionConfig.maxWarmSessionCount)

        let tooManyJson = """
        {"host":"h","port":22,"username":"u","historyTail":2000,
         "speechLocale":"en-US","autoScrollToBottom":false,
         "maxWarmSessions":999,"inputBarKeys":[]}
        """
        let tooMany = try JSONDecoder().decode(
            ConnectionConfig.self,
            from: tooManyJson.data(using: .utf8)!
        )
        XCTAssertEqual(tooMany.maxWarmSessions, ConnectionConfig.maxWarmSessionCount)
        XCTAssertEqual(tooMany.effectiveMaxWarmSessions, ConnectionConfig.maxWarmSessionCount)

        let initialized = ConnectionConfig(
            host: "h",
            port: 22,
            username: "u",
            historyTail: 2000,
            speechLocale: "en-US",
            autoScrollToBottom: false,
            maxWarmSessions: -1,
            inputBarKeys: [],
            gridColumns: ConnectionConfig.autoGridColumns,
            cardOrder: [],
            recentBrowserPaths: [],
            gridMirrorRefreshMs: 500,
            homeLayout: ConnectionConfig.gridHomeLayout
        )
        XCTAssertEqual(initialized.maxWarmSessions, ConnectionConfig.minWarmSessionCount)

        var manuallyMutated = ConnectionConfig.defaults
        manuallyMutated.maxWarmSessions = 999
        XCTAssertEqual(manuallyMutated.effectiveMaxWarmSessions, ConnectionConfig.maxWarmSessionCount)
    }

    func testConnectionConfigClampsDecodedGlobalRefreshDefault() throws {
        let tooFastJson = """
        {"host":"h","port":22,"username":"u","historyTail":2000,
         "speechLocale":"en-US","autoScrollToBottom":false,
         "maxWarmSessions":3,"inputBarKeys":[],"gridMirrorRefreshMs":1}
        """
        let tooSlowJson = """
        {"host":"h","port":22,"username":"u","historyTail":2000,
         "speechLocale":"en-US","autoScrollToBottom":false,
         "maxWarmSessions":3,"inputBarKeys":[],"gridMirrorRefreshMs":999999}
        """

        let tooFast = try JSONDecoder().decode(
            ConnectionConfig.self,
            from: tooFastJson.data(using: .utf8)!
        )
        let tooSlow = try JSONDecoder().decode(
            ConnectionConfig.self,
            from: tooSlowJson.data(using: .utf8)!
        )

        XCTAssertEqual(tooFast.gridMirrorRefreshMs, ConnectionConfig.minSessionRefreshMs)
        XCTAssertEqual(tooFast.refreshIntervalMs(for: .tmux(42)), ConnectionConfig.minSessionRefreshMs)
        XCTAssertEqual(tooSlow.gridMirrorRefreshMs, ConnectionConfig.maxSessionRefreshMs)
        XCTAssertEqual(tooSlow.refreshIntervalMs(for: .tmux(42)), ConnectionConfig.maxSessionRefreshMs)
    }

    func testConnectionConfigInitializerClampsGlobalRefreshDefault() {
        let config = ConnectionConfig(
            host: "h",
            port: 22,
            username: "u",
            historyTail: 2000,
            speechLocale: "en-US",
            autoScrollToBottom: false,
            maxWarmSessions: 3,
            inputBarKeys: [],
            gridColumns: 0,
            cardOrder: [],
            recentBrowserPaths: [],
            gridMirrorRefreshMs: 1,
            homeLayout: "grid"
        )

        XCTAssertEqual(config.gridMirrorRefreshMs, ConnectionConfig.minSessionRefreshMs)
        XCTAssertEqual(config.refreshIntervalMs(for: .tmux(42)), ConnectionConfig.minSessionRefreshMs)
    }

    func testConnectionConfigEffectiveGlobalRefreshClampsManuallyMutatedDefault() {
        var config = ConnectionConfig.defaults

        config.gridMirrorRefreshMs = 1
        XCTAssertEqual(config.effectiveGridMirrorRefreshMs, ConnectionConfig.minSessionRefreshMs)
        XCTAssertEqual(config.refreshIntervalMs(for: .tmux(42)), ConnectionConfig.minSessionRefreshMs)

        config.gridMirrorRefreshMs = 999_999
        XCTAssertEqual(config.effectiveGridMirrorRefreshMs, ConnectionConfig.maxSessionRefreshMs)
        XCTAssertEqual(config.refreshIntervalMs(for: .tmux(42)), ConnectionConfig.maxSessionRefreshMs)
    }

    func testConnectionConfigStoresClearsAndClampsSessionRefreshOverrides() {
        var config = ConnectionConfig.defaults
        let key = WarmKey.tmux(7)

        config.setRefreshIntervalMs(15_000, for: key)
        XCTAssertEqual(config.sessionRefreshMs[key.encodedString], 15_000)
        XCTAssertEqual(config.refreshIntervalMs(for: key), 15_000)

        config.setRefreshIntervalMs(1, for: key)
        XCTAssertEqual(config.refreshIntervalMs(for: key), ConnectionConfig.minSessionRefreshMs)

        config.setRefreshIntervalMs(999_999, for: key)
        XCTAssertEqual(config.refreshIntervalMs(for: key), ConnectionConfig.maxSessionRefreshMs)

        config.clearRefreshInterval(for: key)
        XCTAssertNil(config.sessionRefreshMs[key.encodedString])
        XCTAssertEqual(config.refreshIntervalMs(for: key), config.gridMirrorRefreshMs)
    }

    func testConnectionConfigRefreshIntervalClampsManuallyMutatedOverride() {
        var config = ConnectionConfig.defaults
        let key = WarmKey.tmux(7)

        config.sessionRefreshMs[key.encodedString] = 1
        XCTAssertEqual(config.refreshIntervalMs(for: key), ConnectionConfig.minSessionRefreshMs)

        config.sessionRefreshMs[key.encodedString] = 999_999
        XCTAssertEqual(config.refreshIntervalMs(for: key), ConnectionConfig.maxSessionRefreshMs)
    }

    func testGridRefreshPolicyClassifiesActiveFastSlowAndBrowserCards() {
        let active = WarmKey.tmux(1)
        let previous = WarmKey.tmux(2)
        let fast = WarmKey.tmux(3)
        let slow = WarmKey.tmux(4)

        XCTAssertEqual(
            GridRefreshPolicy.decision(
                for: active,
                effectiveIntervalMs: 60_000,
                activeKey: active,
                previousActiveKey: previous
            ).previewMode,
            .live
        )
        XCTAssertFalse(
            GridRefreshPolicy.decision(
                for: active,
                effectiveIntervalMs: 60_000,
                activeKey: active,
                previousActiveKey: previous
            ).shouldSnapshotPoll
        )

        let previousDecision = GridRefreshPolicy.decision(
            for: previous,
            effectiveIntervalMs: 60_000,
            activeKey: active,
            previousActiveKey: previous,
            warmBudgetAllowsLive: false
        )
        XCTAssertEqual(previousDecision.previewMode, .snapshot)
        XCTAssertEqual(previousDecision.warmPriority, .previousActive)
        XCTAssertTrue(previousDecision.shouldSnapshotPoll)

        let fastDecision = GridRefreshPolicy.decision(
            for: fast,
            effectiveIntervalMs: 2_000,
            activeKey: active,
            previousActiveKey: previous
        )
        XCTAssertEqual(fastDecision.previewMode, .live)
        XCTAssertEqual(fastDecision.warmPriority, .highPriority)

        let slowDecision = GridRefreshPolicy.decision(
            for: slow,
            effectiveIntervalMs: 15_000,
            activeKey: active,
            previousActiveKey: previous
        )
        XCTAssertEqual(slowDecision.previewMode, .snapshot)
        XCTAssertNil(slowDecision.warmPriority)
        XCTAssertTrue(slowDecision.shouldSnapshotPoll)

        let browserDecision = GridRefreshPolicy.decision(
            for: .browser(UUID()),
            effectiveIntervalMs: 500,
            activeKey: active,
            previousActiveKey: previous
        )
        XCTAssertEqual(browserDecision.previewMode, .notApplicable)
        XCTAssertFalse(browserDecision.shouldSnapshotPoll)
    }

    func testGridRefreshSchedulerReturnsOnlyDueNonLiveTmuxSessions() {
        let now = Date(timeIntervalSince1970: 10)
        let due = GridRefreshPolicy.dueTmuxSessionIds(
            sessionIds: [1, 2, 3, 4],
            intervalsMs: [1: 500, 2: 5_000, 3: 60_000, 4: 500],
            lastPolledAt: [
                1: Date(timeIntervalSince1970: 9.4),
                2: Date(timeIntervalSince1970: 6),
                3: Date(timeIntervalSince1970: 0),
                4: Date(timeIntervalSince1970: 0)
            ],
            now: now,
            liveSessionIds: [4]
        )

        XCTAssertEqual(due, [1])
    }

    func testGridRefreshPolicyClampsPathologicalIntervalsAtUseSites() {
        let now = Date(timeIntervalSince1970: 100)

        let tooFastDue = GridRefreshPolicy.dueTmuxSessionIds(
            sessionIds: [1],
            intervalsMs: [1: 1],
            lastPolledAt: [1: now.addingTimeInterval(-0.25)],
            now: now,
            liveSessionIds: []
        )
        XCTAssertEqual(
            tooFastDue,
            [],
            "Pathological sub-minimum intervals should not repoll before the 500ms floor"
        )

        let tooSlowDue = GridRefreshPolicy.dueTmuxSessionIds(
            sessionIds: [2],
            intervalsMs: [2: 999_999],
            lastPolledAt: [2: now.addingTimeInterval(-70)],
            now: now,
            liveSessionIds: []
        )
        XCTAssertEqual(
            tooSlowDue,
            [2],
            "Pathological over-maximum intervals should clamp to the 60s ceiling"
        )

        let plan = GridRefreshPolicy.plan(
            tmuxSessionIds: [1, 2],
            effectiveIntervalsMs: [1: 1, 2: 999_999],
            activeKey: nil,
            previousActiveKey: nil,
            maxWarmSessions: 2,
            lastPolledAt: [:],
            now: now
        )

        XCTAssertEqual(plan.liveTmuxSessionIds, [1])
        XCTAssertEqual(plan.snapshotIntervalsMs, [2: ConnectionConfig.maxSessionRefreshMs])
    }

    func testGridPreviewPollAttemptTrackerThrottlesFailuresByInterval() {
        var tracker = GridPreviewPollAttemptTracker()
        let start = Date(timeIntervalSince1970: 100)
        let intervals = [1: 60_000]

        XCTAssertEqual(
            tracker.dueSessionIds(intervalsMs: intervals, now: start),
            [1]
        )

        tracker.recordAttempt(sessionId: 1, at: start)

        XCTAssertEqual(
            tracker.dueSessionIds(
                intervalsMs: intervals,
                now: start.addingTimeInterval(0.25)
            ),
            [],
            "A failed capture attempt must still throttle the next retry by the card interval"
        )
        XCTAssertEqual(
            tracker.dueSessionIds(
                intervalsMs: intervals,
                now: start.addingTimeInterval(60)
            ),
            [1]
        )
    }

    func testGridPreviewPollAttemptTrackerPreservesRemainingSessionsAcrossScheduleChanges() {
        var tracker = GridPreviewPollAttemptTracker()
        let start = Date(timeIntervalSince1970: 100)
        tracker.recordAttempt(sessionId: 1, at: start)
        tracker.recordAttempt(sessionId: 2, at: start)

        tracker.prune(keepingSessionIds: [1])

        XCTAssertEqual(
            tracker.dueSessionIds(
                intervalsMs: [1: 60_000],
                now: start.addingTimeInterval(1)
            ),
            [],
            "Restarting the poller with a new schedule must not immediately repoll retained slow sessions"
        )
        XCTAssertEqual(
            tracker.dueSessionIds(
                intervalsMs: [1: 60_000],
                now: start.addingTimeInterval(60)
            ),
            [1]
        )
    }

    @MainActor
    func testTmuxPreviewPollerStopPreservesAttemptThrottleAcrossVisibilityRestart() {
        let poller = TmuxPreviewPoller(client: SSHTmuxClient())
        let start = Date(timeIntervalSince1970: 100)
        let intervals = [1: 60_000]

        poller.start(intervalsMs: intervals)
        poller.recordAttemptForTesting(sessionId: 1, at: start)

        poller.stop()
        poller.stop()
        XCTAssertFalse(poller.isRunningForTesting)
        XCTAssertTrue(poller.activeIntervalsForTesting.isEmpty)

        poller.start(intervalsMs: intervals)

        XCTAssertEqual(
            poller.dueSessionIdsForTesting(
                intervalsMs: intervals,
                now: start.addingTimeInterval(1)
            ),
            [],
            "Repeated stops for drawer/offline visibility must not make a slow card immediately due on restart"
        )
        XCTAssertEqual(
            poller.dueSessionIdsForTesting(
                intervalsMs: intervals,
                now: start.addingTimeInterval(60)
            ),
            [1]
        )

        poller.stop(preserveAttemptTimestamps: false)
    }

    func testGridPreviewPollScheduleSuppressesStaleCompletedCaptures() {
        let started = [1: 60_000, 2: 500]

        XCTAssertTrue(
            GridPreviewPollSchedule.shouldPublishCompletedCapture(
                sessionId: 1,
                startedIntervalsMs: started,
                currentIntervalsMs: [1: 60_000, 3: 500],
                startedGeneration: 7,
                currentGeneration: 7
            ),
            "Changing other cards must not discard a still-current completed capture"
        )
        XCTAssertFalse(
            GridPreviewPollSchedule.shouldPublishCompletedCapture(
                sessionId: 1,
                startedIntervalsMs: started,
                currentIntervalsMs: [2: 500],
                startedGeneration: 7,
                currentGeneration: 7
            ),
            "A removed session should not publish after a poller stop/restart"
        )
        XCTAssertFalse(
            GridPreviewPollSchedule.shouldPublishCompletedCapture(
                sessionId: 1,
                startedIntervalsMs: started,
                currentIntervalsMs: [1: 500, 2: 500],
                startedGeneration: 7,
                currentGeneration: 7
            ),
            "An interval change means the completed capture belongs to an obsolete schedule"
        )
        XCTAssertFalse(
            GridPreviewPollSchedule.shouldPublishCompletedCapture(
                sessionId: 1,
                startedIntervalsMs: started,
                currentIntervalsMs: started,
                startedGeneration: 7,
                currentGeneration: 8
            ),
            "A stop/restart with identical intervals is still a different schedule generation"
        )
    }

    func testGestureAwareRootRefreshPolicySkipsInitialDuplicateReplacement() {
        XCTAssertFalse(
            GestureAwareRootRefreshPolicy.shouldReplaceRoot(
                lastFingerprint: 42,
                nextFingerprint: 42
            ),
            "makeUIView seeds the initial fingerprint, so the first update must not rebuild the hosted grid"
        )
        XCTAssertTrue(
            GestureAwareRootRefreshPolicy.shouldReplaceRoot(
                lastFingerprint: 42,
                nextFingerprint: 43
            )
        )
    }

    func testTerminalDelegateSendGateDropsReplayEmissionsAtDelegateTime() {
        let gate = TerminalDelegateSendGate()

        XCTAssertFalse(gate.isSuppressed())

        gate.setSuppressed(true)
        let suppressedAtEmission = gate.isSuppressed()
        gate.setSuppressed(false)

        XCTAssertTrue(
            suppressedAtEmission,
            "Replay responses must be dropped based on the delegate emission time, not a later async send task"
        )
        XCTAssertFalse(gate.isSuppressed())
    }

    func testTerminalDelegateSendGateSnapshotsTargetAtDelegateEmissionTime() {
        let gate = TerminalDelegateSendGate()
        let first = WarmKey.tmux(201)
        let second = WarmKey.tmux(202)

        gate.setSendTarget(key: first, isPopup: false)
        let emittedTarget = gate.sendTarget()
        gate.setSendTarget(key: second, isPopup: true)
        let laterTarget = gate.sendTarget()

        XCTAssertEqual(emittedTarget.key, first)
        XCTAssertFalse(emittedTarget.isPopup)
        XCTAssertEqual(laterTarget.key, second)
        XCTAssertTrue(laterTarget.isPopup)
    }

    func testGridRefreshIntervalPresetsMatchStoredConfigContract() {
        let presets = GridRefreshIntervalPreset.cardMenuPresets

        XCTAssertEqual(presets.map(\.label), ["默认", "0.5 秒", "2 秒", "5 秒", "15 秒", "60 秒"])
        XCTAssertEqual(presets.map(\.valueMs), [nil, 500, 2_000, 5_000, 15_000, 60_000])
    }

    func testGridRefreshPolicyPlansWarmPriorityBeforeSnapshotPolling() {
        let now = Date(timeIntervalSince1970: 10)

        let plan = GridRefreshPolicy.plan(
            tmuxSessionIds: [1, 2, 3, 4, 5],
            effectiveIntervalsMs: [
                1: 60_000,
                2: 60_000,
                3: 500,
                4: 2_000,
                5: 5_000
            ],
            activeKey: .tmux(1),
            previousActiveKey: .tmux(2),
            maxWarmSessions: 3,
            lastPolledAt: [
                4: Date(timeIntervalSince1970: 7),
                5: Date(timeIntervalSince1970: 9)
            ],
            now: now
        )

        XCTAssertEqual(plan.liveTmuxSessionIds, [1, 2, 3])
        XCTAssertEqual(plan.snapshotIntervalsMs, [4: 2_000, 5: 5_000])
        XCTAssertEqual(plan.dueSnapshotTmuxSessionIds, [4])
    }

    func testGridRefreshPolicyKeepsActiveLiveEvenWhenWarmBudgetIsZero() {
        let now = Date(timeIntervalSince1970: 10)

        let plan = GridRefreshPolicy.plan(
            tmuxSessionIds: [1, 2],
            effectiveIntervalsMs: [1: 60_000, 2: 500],
            activeKey: .tmux(1),
            previousActiveKey: nil,
            maxWarmSessions: 0,
            lastPolledAt: [:],
            now: now
        )

        XCTAssertEqual(plan.liveTmuxSessionIds, [1])
        XCTAssertEqual(plan.snapshotIntervalsMs, [2: 500])
        XCTAssertEqual(plan.dueSnapshotTmuxSessionIds, [2])
    }

    func testGridRefreshPolicySixSessionSmokeKeepsSlowCardsOffLiveAndLowPollOverTenSeconds() {
        let ids = [1, 2, 3, 4, 5, 6]
        let intervals = [
            1: 500,
            2: 2_000,
            3: 15_000,
            4: 15_000,
            5: 60_000,
            6: 60_000
        ]
        let active = WarmKey.tmux(1)
        let previous = WarmKey.tmux(2)
        let start = Date(timeIntervalSince1970: 100)
        var lastPolledAt: [Int: Date] = [:]
        var pollCounts: [Int: Int] = [:]

        for second in 0...10 {
            let now = start.addingTimeInterval(TimeInterval(second))
            let plan = GridRefreshPolicy.plan(
                tmuxSessionIds: ids,
                effectiveIntervalsMs: intervals,
                activeKey: active,
                previousActiveKey: previous,
                maxWarmSessions: 2,
                lastPolledAt: lastPolledAt,
                now: now
            )

            XCTAssertEqual(
                plan.liveTmuxSessionIds,
                [1, 2],
                "Only active/previous fast work should stay live in the six-session smoke"
            )
            XCTAssertEqual(Set(plan.snapshotIntervalsMs.keys), [3, 4, 5, 6])

            for id in plan.dueSnapshotTmuxSessionIds {
                pollCounts[id, default: 0] += 1
                lastPolledAt[id] = now
            }
        }

        XCTAssertEqual(pollCounts[3], 1)
        XCTAssertEqual(pollCounts[4], 1)
        XCTAssertEqual(pollCounts[5], 1)
        XCTAssertEqual(pollCounts[6], 1)
    }
}
