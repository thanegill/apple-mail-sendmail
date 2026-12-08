import ApplicationServices
import Foundation
import SendmailCore
import Testing

private let emlURL = URL(fileURLWithPath: "/tmp/sendmail-test/compose-1.eml")

private final class PermissionCounter {
    var checks = 0
}

private final class TraceLog {
    var lines: [String] = []
}

private func delivery(
    _ mail: FakeMail, granted: Bool = true, counter: PermissionCounter = PermissionCounter(), trace: TraceLog = TraceLog()
) -> AXEmlDelivery {
    AXEmlDelivery(
        ax: mail,
        workspace: mail,
        clock: mail,
        accessibility: AccessibilityPermission(osMajorVersion: 27) {
            counter.checks += 1
            return granted
        },
        trace: { trace.lines.append($0) }
    )
}

/// `subject` defaults to the title FakeMail shows. Returns the error thrown.
private func runEml(
    _ mail: FakeMail, send: Bool, subject: String? = nil, granted: Bool = true, trace: TraceLog = TraceLog()
) -> Error? {
    do {
        try delivery(mail, granted: granted, trace: trace).deliverEml(emlURL: emlURL, subject: subject ?? mail.messageTitle, send: send)
        return nil
    } catch {
        return error
    }
}

private func expectFailure(_ error: Error?, containing text: String, sourceLocation: SourceLocation = #_sourceLocation) {
    guard let error = error as? DeliveryError else {
        Issue.record("expected an DeliveryError containing \"\(text)\", got \(String(describing: error))", sourceLocation: sourceLocation)
        return
    }
    #expect(error.message.contains(text), "expected \"\(text)\" in: \(error.message)", sourceLocation: sourceLocation)
}

private func expectSuccess(_ error: Error?, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(error == nil, "expected success, got \(String(describing: error))", sourceLocation: sourceLocation)
}

@Suite struct AXEmlDeliveryTests {
    // MARK: Happy paths

    @Test func draft_presses_send_again_once_on_the_viewer_and_leaves_the_compose_open() throws {
        let mail = FakeMail()
        expectSuccess(runEml(mail, send: false))
        #expect(mail.openedURLs == [emlURL])
        #expect(mail.presses == [FakeMail.Press(item: "Send Again", keyWindow: mail.viewerID)])
        #expect(mail.isOpen(mail.composeID), "the draft compose must stay open")
        #expect(mail.sentWindows.isEmpty, "a draft must not be sent")
        #expect(mail.closedByButton == [mail.viewerID!])
    }

    @Test func send_presses_send_once_on_the_compose_and_succeeds_when_it_closes() throws {
        let mail = FakeMail()
        expectSuccess(runEml(mail, send: true))
        #expect(mail.presses == [
            FakeMail.Press(item: "Send Again", keyWindow: mail.viewerID),
            FakeMail.Press(item: "Send", keyWindow: mail.composeID),
        ])
        #expect(mail.sentWindows == [mail.composeID!])
        #expect(!mail.isOpen(mail.composeID))
        #expect(mail.closedByButton == [mail.viewerID!])
    }

    @Test func launches_mail_without_activating_when_it_is_not_running() throws {
        let mail = FakeMail()
        mail.mailRunning = false
        expectSuccess(runEml(mail, send: false))
        #expect(mail.launches == 1)
    }

    @Test func accessibility_denied_touches_neither_mail_nor_launch_services() throws {
        let mail = FakeMail()
        let counter = PermissionCounter()
        var thrown: Error?
        do {
            try delivery(mail, granted: false, counter: counter).deliverEml(emlURL: emlURL, subject: mail.messageTitle, send: true)
        } catch {
            thrown = error
        }
        #expect(thrown is AccessibilityNotGranted, "got \(String(describing: thrown))")
        #expect(counter.checks == 1)
        #expect(mail.axCalls == 0)
        #expect(mail.launches == 0)
        #expect(mail.openedURLs.isEmpty)
    }

    @Test func mail_accessibility_interface_never_answering_times_out_before_opening() throws {
        let mail = FakeMail()
        mail.axAnswers = false
        expectFailure(runEml(mail, send: false), containing: "Mail's accessibility interface did not answer within 10s")
        #expect(mail.openedURLs.isEmpty)
    }

    // MARK: Finding the windows

    @Test func viewer_never_appearing_times_out_after_5s_without_pressing() throws {
        let mail = FakeMail()
        mail.viewerAppears = false
        let error = runEml(mail, send: true)
        expectFailure(error, containing: "Mail did not open a viewer for the eml within 5s")
        #expect(mail.presses.isEmpty)
    }

    @Test func stray_standard_window_with_the_viewer_fails_closed_without_pressing() throws {
        let mail = FakeMail()
        mail.strayWindowWithViewer = true
        expectFailure(runEml(mail, send: true), containing: "Mail opened more than one new window while waiting for the eml viewer; refusing to guess which is ours (found 2)")
        #expect(mail.presses.isEmpty)
    }

    @Test func new_non_standard_window_is_not_taken_for_the_viewer() throws {
        let mail = FakeMail()
        mail.strayPanelWithViewer = true
        expectSuccess(runEml(mail, send: false))
        #expect(mail.presses == [FakeMail.Press(item: "Send Again", keyWindow: mail.viewerID)])
    }

    @Test func compose_never_appearing_times_out_and_send_again_is_pressed_only_once() throws {
        let mail = FakeMail()
        mail.composeAppears = false
        expectFailure(runEml(mail, send: true), containing: "Compose window did not appear after Send Again within 5s")
        try #require(mail.sendAgainPresses.count == 1)
        #expect(mail.sendPresses.isEmpty)
    }

    // MARK: Key-window guard

    @Test func wrong_key_window_refuses_and_never_presses_into_the_users_compose() throws {
        let mail = FakeMail()
        let bystander = mail.addBystanderCompose()
        mail.focusStuckOn = bystander
        expectFailure(runEml(mail, send: true), containing: "The eml viewer window did not pass the key-window check within 3s; the Message > Send Again press was not sent. Last failed check: the key window (AXFocusedWindow) is not the eml viewer window")
        #expect(mail.presses.isEmpty, "nothing may be pressed while another window is key: \(mail.presses)")
        #expect(mail.sentWindows.isEmpty, "the user's compose must not be sent")
        #expect(mail.isOpen(bystander))
    }

    @Test func wrong_main_window_refuses_and_never_presses() throws {
        let mail = FakeMail()
        mail.mainStuckOn = mail.addBystanderCompose()
        expectFailure(runEml(mail, send: false), containing: "Last failed check: the main window (AXMainWindow) is not the eml viewer window")
        #expect(mail.presses.isEmpty)
    }

    @Test func target_that_is_no_longer_a_standard_window_is_not_pressed() throws {
        let mail = FakeMail()
        mail.viewerTurnsNonStandardWhenRaised = true
        expectFailure(runEml(mail, send: false), containing: "Last failed check: the eml viewer window is not an AXStandardWindow")
        #expect(mail.presses.isEmpty)
    }

    @Test func mail_not_frontmost_refuses_and_never_presses() throws {
        let mail = FakeMail()
        mail.refusesFrontmost = true
        expectFailure(runEml(mail, send: false), containing: "Last failed check: Mail is not the frontmost app")
        #expect(mail.presses.isEmpty)
    }

    @Test func sheet_on_the_compose_before_send_refuses_to_press_send() throws {
        let mail = FakeMail()
        mail.composeArrivesWithSheet = true
        expectFailure(runEml(mail, send: true), containing: "Last failed check: the compose window has a sheet open")
        #expect(mail.sendPresses.isEmpty)
        #expect(mail.sentWindows.isEmpty)
    }

    @Test func plan_runs_every_guard_and_window_check_before_each_press() throws {
        for send in [false, true] {
            var presses = 0
            for step in EmlPlan.steps(emlPath: emlURL.path, send: send) {
                switch step {
                case let .pressMenuItem(_, _, checks, verify, _), let .pressUntilWindowCloses(_, _, checks, verify, _, _, _, _):
                    presses += 1
                    #expect(checks == GuardCheck.allCases)
                    #expect(verify == [.titleMatchesSubject])
                default:
                    continue
                }
            }
            #expect(presses == (send ? 2 : 1))
        }
    }

    @Test func compose_closed_before_the_first_send_press_is_an_error() throws {
        let mail = FakeMail()
        mail.composeClosedByUserAfter = 0.05
        expectFailure(runEml(mail, send: true), containing: "The compose window closed before the Message > Send press")
        #expect(mail.sendPresses.isEmpty)
    }

    // MARK: Finding menu items by shortcut

    @Test func english_menus_find_both_items_by_their_shortcut() throws {
        let mail = FakeMail()
        let trace = TraceLog()
        expectSuccess(runEml(mail, send: true, trace: trace))
        #expect(trace.lines == [
            #"the eml viewer window's title (AXTitle) "Test Subject" matches the Subject"#,
            "pressing Message > Send Again on the eml viewer window, found by its shift-cmd-D shortcut",
            #"the compose window's title (AXTitle) "Test Subject" matches the Subject"#,
            "pressing Message > Send on the compose window, found by its shift-cmd-D shortcut",
        ])
    }

    @Test func localized_menus_with_the_same_shortcuts_draft_and_send() throws {
        for send in [false, true] {
            let mail = FakeMail()
            mail.menus = FakeMail.germanMenus
            expectSuccess(runEml(mail, send: send))
            var wanted = [FakeMail.Press(item: "Send Again", keyWindow: mail.viewerID)]
            if send { wanted.append(FakeMail.Press(item: "Send", keyWindow: mail.composeID)) }
            #expect(mail.presses == wanted)
            #expect(mail.sentWindows == (send ? [mail.composeID!] : []))
        }
    }

    @Test func two_enabled_items_with_the_shortcut_fail_closed_without_pressing() throws {
        let mail = FakeMail()
        mail.menus.insert(FakeMail.Menu(title: "Format", items: [
            FakeMail.MenuEntry(title: "Stray", commandCharacter: "D", modifiers: 1),
        ]), at: 1)
        expectFailure(runEml(mail, send: true), containing: "Mail has 2 enabled menu items with the shift-cmd-D shortcut; refusing to guess which one is Message > Send Again, and nothing was pressed")
        #expect(mail.presses.isEmpty, "nothing may be pressed when the shortcut is ambiguous: \(mail.presses)")
    }

    @Test func no_item_with_the_shortcut_falls_back_to_the_english_title() throws {
        let mail = FakeMail()
        mail.menus = FakeMail.withoutShortcuts(FakeMail.englishMenus)
        let trace = TraceLog()
        expectSuccess(runEml(mail, send: true, trace: trace))
        #expect(mail.sentWindows == [mail.composeID!])
        #expect(trace.lines.filter { $0.hasPrefix("pressing") } == [
            "pressing Message > Send Again on the eml viewer window, found by its English title (no enabled item has the shift-cmd-D shortcut)",
            "pressing Message > Send on the compose window, found by its English title (no enabled item has the shift-cmd-D shortcut)",
        ])
    }

    @Test func localized_menus_without_the_shortcut_fail_closed_without_pressing() throws {
        let mail = FakeMail()
        mail.menus = FakeMail.withoutShortcuts(FakeMail.germanMenus)
        expectFailure(runEml(mail, send: false), containing: "Last failed check: no enabled menu item has the shift-cmd-D shortcut, and Mail's Message > Send Again menu item was not found by title")
        #expect(mail.presses.isEmpty)
    }

    @Test func disabled_item_with_the_shortcut_is_ignored() throws {
        let mail = FakeMail()
        mail.menus.insert(FakeMail.Menu(title: "Format", items: [
            FakeMail.MenuEntry(title: "Stray", commandCharacter: "D", modifiers: 1, disabled: true),
        ]), at: 1)
        let trace = TraceLog()
        expectSuccess(runEml(mail, send: true, trace: trace))
        #expect(mail.presses.map(\.item) == ["Send Again", "Send"])
        let pressLines = trace.lines.filter { $0.hasPrefix("pressing") }
        try #require(pressLines.count == 2)
        #expect(pressLines.allSatisfy { $0.hasSuffix("found by its shift-cmd-D shortcut") }, "\(trace.lines)")
    }

    @Test func dictation_d_with_other_modifiers_is_not_the_shortcut() throws {
        let mail = FakeMail()
        mail.menus = FakeMail.germanMenus
        mail.menus[2].items.removeAll { $0.action == .sendAgain }
        mail.menus[2].items.append(FakeMail.MenuEntry(title: "Erneut senden", action: .sendAgain))
        expectFailure(runEml(mail, send: false), containing: "no enabled menu item has the shift-cmd-D shortcut")
        #expect(mail.presses.isEmpty, "Start Dictation (D, modifiers 24) must never be pressed: \(mail.presses)")
    }

    @Test func plan_finds_both_presses_by_shift_cmd_d_with_the_english_title_as_fallback() throws {
        let targets = EmlPlan.steps(emlPath: emlURL.path, send: true).compactMap { step -> MenuItemTarget? in
            switch step {
            case let .pressMenuItem(item, _, _, _, _), let .pressUntilWindowCloses(item, _, _, _, _, _, _, _):
                return item
            default:
                return nil
            }
        }
        #expect(targets == [.sendAgain, .send])
        #expect(targets.map(\.shortcutName) == ["shift-cmd-D", "shift-cmd-D"])
        #expect(targets.map(\.fallbackName) == ["Message > Send Again", "Message > Send"])
    }

    // MARK: Window contents

    @Test func stray_viewer_for_another_message_in_place_of_ours_is_refused_without_pressing() throws {
        let mail = FakeMail()
        mail.strayViewerInsteadOfViewer = "Quarterly Report"
        expectFailure(runEml(mail, send: true), containing: #"The eml viewer window does not show this message, so it may be a stray window and not ours; the Message > Send Again press was not sent: the eml viewer window's title (AXTitle) is "Quarterly Report", but the message's Subject is "Test Subject""#)
        #expect(mail.presses.isEmpty, "a stray viewer must not be pressed: \(mail.presses)")
        #expect(mail.composeID == nil)
    }

    @Test func stray_compose_in_place_of_ours_is_refused_before_send() throws {
        let mail = FakeMail()
        mail.strayComposeInsteadOfCompose = "New Message"
        expectFailure(runEml(mail, send: true), containing: #"the Message > Send press was not sent: the compose window's title (AXTitle) is "New Message", but the message's Subject is "Test Subject""#)
        #expect(mail.sendPresses.isEmpty, "a stray compose must not be sent: \(mail.presses)")
        #expect(mail.sentWindows.isEmpty)
    }

    @Test func matching_viewer_and_compose_titles_are_accepted() throws {
        for send in [false, true] {
            let mail = FakeMail()
            mail.messageTitle = "Invoice 2026-11 \u{2014} caf\u{e9}"
            let trace = TraceLog()
            expectSuccess(runEml(mail, send: send, trace: trace))
            try #require(mail.presses.count == (send ? 2 : 1))
            #expect(!trace.lines.contains { $0.contains("not checked") }, "\(trace.lines)")
        }
    }

    @Test func title_that_differs_only_in_case_is_refused() throws {
        let mail = FakeMail()
        mail.messageTitle = "test subject"
        expectFailure(runEml(mail, send: false, subject: "Test Subject"), containing: #"the eml viewer window's title (AXTitle) is "test subject", but the message's Subject is "Test Subject""#)
        #expect(mail.presses.isEmpty)
    }

    @Test func title_that_is_only_a_prefix_of_the_subject_is_refused() throws {
        let mail = FakeMail()
        mail.messageTitle = "Test"
        expectFailure(runEml(mail, send: false, subject: "Test Subject"), containing: "does not show this message")
        #expect(mail.presses.isEmpty)
    }

    @Test func empty_subject_skips_the_title_check_relies_on_the_diff_and_traces_it() throws {
        for subject in ["", " \n\t "] {
            let mail = FakeMail()
            mail.messageTitle = "Kein Betreff"
            let trace = TraceLog()
            expectSuccess(runEml(mail, send: true, subject: subject, trace: trace))
            #expect(mail.presses.map(\.item) == ["Send Again", "Send"])
            #expect(trace.lines.filter { $0.contains("no Subject") } == [
                "the message has no Subject, so Mail titles the eml viewer window with a localized placeholder; its title is not checked, and the window diff alone identifies it",
                "the message has no Subject, so Mail titles the compose window with a localized placeholder; its title is not checked, and the window diff alone identifies it",
            ])
            #expect(!trace.lines.contains { $0.contains("matches the Subject") }, "\(trace.lines)")
        }
    }

    @Test func subject_whitespace_is_normalized_on_both_sides() throws {
        let cases: [(subject: String, title: String)] = [
            ("  Weekly\n report\t\tfor  you  ", "Weekly report for you"),
            ("Weekly report for you", " Weekly  report\nfor you "),
            ("Weekly\r\n report", "Weekly report"),
        ]
        for (subject, title) in cases {
            let mail = FakeMail()
            mail.messageTitle = title
            let trace = TraceLog()
            expectSuccess(runEml(mail, send: true, subject: subject, trace: trace))
            #expect(mail.sentWindows == [mail.composeID!])
            #expect(trace.lines.filter { $0.contains("matches the Subject") } == [
                "the eml viewer window's title (AXTitle) \(String(reflecting: title)) matches the Subject",
                "the compose window's title (AXTitle) \(String(reflecting: title)) matches the Subject",
            ])
        }
    }

    @Test func normalized_title_collapses_whitespace_runs_and_trims() throws {
        #expect(WindowCheck.normalizedTitle("  a \n\t b  c\r\n") == "a b c")
        #expect(WindowCheck.normalizedTitle(" \n ") == "")
        #expect(WindowCheck.normalizedTitle("A b") == "A b")
    }

    @Test func compose_title_that_settles_on_the_subject_within_the_guard_timeout_is_accepted() throws {
        let mail = FakeMail()
        mail.composeTitleDelay = 1
        expectSuccess(runEml(mail, send: true))
        #expect(mail.sentWindows == [mail.composeID!])
    }

    @Test func no_subject_send_confirmation_sheet_fails_closed_saying_send_needs_a_subject() throws {
        let mail = FakeMail()
        mail.messageTitle = "Kein Betreff"
        mail.sheetOnSend = true
        expectFailure(runEml(mail, send: true, subject: ""), containing: "Mail is asking to confirm sending a message with no Subject (a sheet opened on the compose window after the Message > Send press); it is not confirmed, and the message was not sent. --send needs a Subject: add a non-empty Subject header, or leave out --send to get a draft")
        try #require(mail.sendPresses.count == 1)
        #expect(mail.sentWindows.isEmpty)
    }

    // MARK: Send retry

    @Test func send_ignored_once_then_accepted_presses_twice_and_succeeds() throws {
        let mail = FakeMail()
        mail.sendIgnoredTimes = 1
        expectSuccess(runEml(mail, send: true))
        try #require(mail.sendPresses.count == 2)
        #expect(mail.sentWindows == [mail.composeID!])
    }

    @Test func press_reporting_cannot_complete_after_acting_is_not_retried() throws {
        let mail = FakeMail()
        mail.sendPressResult = .cannotComplete
        expectSuccess(runEml(mail, send: true))
        try #require(mail.sendPresses.count == 1)
        #expect(mail.sentWindows == [mail.composeID!])
    }

    @Test func press_reporting_cannot_complete_without_acting_is_retried_while_the_compose_is_open() throws {
        let mail = FakeMail()
        mail.sendPressResult = .cannotComplete
        mail.sendIgnoredTimes = 1
        expectSuccess(runEml(mail, send: true))
        try #require(mail.sendPresses.count == 2)
        #expect(mail.sentWindows == [mail.composeID!])
    }

    @Test func send_never_taken_stops_after_three_presses_and_fails() throws {
        let mail = FakeMail()
        mail.sendIgnoredTimes = 100
        expectFailure(runEml(mail, send: true), containing: "Send did not complete: the compose window is still open after 3 Message > Send presses")
        try #require(mail.sendPresses.count == 3)
        #expect(mail.isOpen(mail.composeID))
    }

    @Test func sheet_after_send_fails_at_once_without_pressing_again() throws {
        let mail = FakeMail()
        mail.sheetOnSend = true
        expectFailure(runEml(mail, send: true), containing: "A sheet is open on the compose window after the Message > Send press")
        try #require(mail.sendPresses.count == 1)
        #expect(mail.sentWindows.isEmpty)
    }

    @Test func send_menu_item_never_enabled_fails_after_10s_without_pressing() throws {
        let mail = FakeMail()
        mail.sendNeverEnabled = true
        expectFailure(runEml(mail, send: true), containing: "Mail's Message > Send menu item (shift-cmd-D) did not become available within 10s; the compose was not sent")
        #expect(mail.sendPresses.isEmpty)
    }

    @Test func every_press_lands_on_the_window_the_step_targets() throws {
        for send in [false, true] {
            let mail = FakeMail()
            mail.addBystanderCompose()
            mail.sendIgnoredTimes = 1
            expectSuccess(runEml(mail, send: send))
            for press in mail.presses {
                let wanted = press.item == "Send Again" ? mail.viewerID : mail.composeID
                #expect(press.keyWindow == wanted)
            }
        }
    }

    // MARK: Plan and dry run

    @Test func draft_plan_prints_one_json_object_per_step() throws {
        let lines = EmlPlan.jsonLines(EmlPlan.steps(emlPath: "/tmp/x/compose-1.eml", send: false))
        #expect(lines == draftPlanLines)
    }

    @Test func send_plan_adds_the_bounded_send_step_before_closing_the_viewer() throws {
        let lines = EmlPlan.jsonLines(EmlPlan.steps(emlPath: "/tmp/x/compose-1.eml", send: true))
        var expected = draftPlanLines
        expected.insert(sendPlanLine, at: expected.count - 1)
        #expect(lines == expected)
    }

    @Test func plan_printer_prints_the_plan_without_touching_mail() throws {
        var printed: [String] = []
        try EmlPlanPrinter { printed.append($0) }.deliverEml(emlURL: URL(fileURLWithPath: "/tmp/x/compose-1.eml"), subject: "s", send: true)
        #expect(printed == EmlPlan.jsonLines(EmlPlan.steps(emlPath: "/tmp/x/compose-1.eml", send: true)))
    }

    @Test func plan_path_with_quotes_and_backslashes_stays_one_json_string() throws {
        let path = "/tmp/odd \"dir\" \\ caf\u{e9}/compose.eml"
        let line = EmlPlan.jsonLines([.openEml(path: path)])[0]
        let decoded = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
        #expect((decoded?["path"] as? String) == path)
        #expect(!line.contains("\n"))
    }
}

private let draftPlanLines = [
    #"{"step":"require_accessibility"}"#,
    #"{"activates":false,"step":"launch_mail","timeout_ms":10000}"#,
    #"{"settle":true,"snapshot":"before_open","step":"snapshot_windows"}"#,
    #"{"activates":true,"path":"/tmp/x/compose-1.eml","step":"open_eml"}"#,
    #"{"since":"before_open","step":"wait_for_new_window","timeout_ms":5000,"window":"viewer"}"#,
    #"{"settle":false,"snapshot":"before_compose","step":"snapshot_windows"}"#,
    #"{"guard":["frontmost","focused_window","main_window","standard_window","no_sheet"],"guard_timeout_ms":3000,"item":{"fallback_menu":"Message","fallback_title":"Send Again","shortcut":"shift-cmd-D"},"step":"press_menu_item","verify":["title_matches_subject"],"window":"viewer"}"#,
    #"{"since":"before_compose","step":"wait_for_new_window","timeout_ms":5000,"window":"compose"}"#,
    #"{"step":"close_window","window":"viewer"}"#,
]

private let sendPlanLine = #"{"gone_timeout_ms":3000,"guard":["frontmost","focused_window","main_window","standard_window","no_sheet"],"guard_timeout_ms":3000,"item":{"fallback_menu":"Message","fallback_title":"Send","shortcut":"shift-cmd-D"},"max_presses":3,"ready_timeout_ms":10000,"step":"press_until_window_closes","verify":["title_matches_subject"],"window":"compose"}"#
