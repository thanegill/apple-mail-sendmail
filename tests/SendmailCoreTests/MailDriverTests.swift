import Foundation
import SendmailCore
import Testing

private func withTempDir(_ body: (TempDir) throws -> Void) throws {
    let tmp = try TempDir()
    defer { tmp.cleanup() }
    try body(tmp)
}

private func syntheticEml(for msg: ParsedMessage) -> Data {
    var headers = "Subject: \(msg.subject)\r\n"
    if !msg.to.isEmpty {
        headers += "To: " + msg.to.map { $0.address }.joined(separator: ", ") + "\r\n"
    }
    headers += "MIME-Version: 1.0\r\n"
    if let html = msg.htmlBody, !html.isEmpty {
        headers += "Content-Type: text/html; charset=utf-8\r\n\r\n"
        return Data((headers + html).utf8)
    } else {
        headers += "Content-Type: text/plain; charset=utf-8\r\n\r\n"
        return Data((headers + msg.body).utf8)
    }
}

private func plainEvents(_ msg: ParsedMessage, options: Options = noUIOptions(), emlBytes: Data? = nil) throws -> AppleEventRecorder {
    let recorder = AppleEventRecorder()
    try withTempDir { tmp in
        try MailDriver.deliver(msg, emlBytes: emlBytes ?? syntheticEml(for: msg), options: options, tmp: tmp, recorder: recorder)
    }
    return recorder
}

private func plainEvents(fromHeader: String) throws -> AppleEventRecorder {
    let input = "From: \(fromHeader)\nTo: u@example.test\nSubject: s\nContent-Type: text/plain\n\nbody\n"
    let msg = MIMEParser.parse(try RFC822Parser.parse(Data(input.utf8)))
    return try plainEvents(msg, emlBytes: Data(input.utf8))
}

private func message(to address: String = "u@h", subject: String = "s", body: String = "b") -> ParsedMessage {
    var msg = ParsedMessage()
    msg.subject = subject
    msg.to = [ParsedAddress(displayName: nil, address: address)]
    msg.body = body
    return msg
}

private func sendThroughPlainPath(_ recorder: AppleEventRecorder) throws {
    var opts = noUIOptions()
    opts.send = true
    try withTempDir { tmp in
        let msg = message()
        try MailDriver.deliver(msg, emlBytes: syntheticEml(for: msg), options: opts, tmp: tmp, recorder: recorder)
    }
}

private func deliverThroughRealPaths(_ msg: ParsedMessage, options: Options) -> (error: Error?, mail: FakeMail, recorder: AppleEventRecorder, tmpFiles: [String]) {
    let mail = FakeMail()
    mail.mailRunning = false
    let recorder = AppleEventRecorder()
    let automation = MailAutomation(
        plain: AppleEventPlainDelivery(events: recorder, workspace: mail, clock: mail),
        eml: AXEmlDelivery(ax: mail, workspace: mail, clock: mail, accessibility: AccessibilityPermission(osMajorVersion: 26) { true })
    )
    var thrown: Error?
    var tmpFiles: [String] = []
    do {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        do {
            try MailDriver.deliver(msg, emlBytes: syntheticEml(for: msg), options: options, tmp: tmp, automation: automation)
        } catch {
            thrown = error
        }
        tmpFiles = (try? FileManager.default.contentsOfDirectory(atPath: tmp.url.path)) ?? []
    } catch {
        thrown = error
    }
    return (thrown, mail, recorder, tmpFiles)
}

private let messageContent = AEValue.specifier(want: "prop", from: recordedMessageSpecifier, form: "prop", seld: .type("ctnt"))

@Suite struct MailDriverTests {
    // MARK: - Plain-text routing

    @Test func plain_message_hands_its_eml_to_the_eml_path_and_sends_no_apple_event() throws {
        try withTempDir { tmp in
            let recorder = AppleEventRecorder()
            let eml = RecordingEmlDelivery()
            let msg = message(subject: "plain-subj", body: "plain body line\n> a line the author quoted\n")
            try MailDriver.deliver(msg, emlBytes: syntheticEml(for: msg), options: Options(), tmp: tmp, recorder: recorder, eml: eml)
            #expect(recorder.events.isEmpty, "a plain message must not send Apple Events by default")
            try #require(eml.calls.count == 1)
            #expect(eml.calls[0].emlExisted, "the eml must exist when the .eml path runs")
            #expect(eml.calls[0].subject == "plain-subj")
            let written = try Data(contentsOf: eml.calls[0].url)
            #expect(written == syntheticEml(for: msg), "the plain .eml must be the bytes main.swift built, body untouched")
        }
    }

    @Test func plain_eml_path_gets_the_send_flag_and_drafts_by_default() throws {
        for send in [false, true] {
            try withTempDir { tmp in
                let eml = RecordingEmlDelivery()
                var opts = Options()
                opts.send = send
                try MailDriver.deliver(message(), emlBytes: syntheticEml(for: message()), options: opts, tmp: tmp, recorder: AppleEventRecorder(), eml: eml)
                #expect(eml.calls.map(\.send) == [send])
            }
        }
    }

    @Test func plain_attachment_rides_inside_the_eml_and_stages_no_file() throws {
        try withTempDir { tmp in
            let recorder = AppleEventRecorder()
            let eml = RecordingEmlDelivery()
            let emlText = "To: u@h\r\n"
                + "Subject: plain-attach\r\n"
                + "MIME-Version: 1.0\r\n"
                + "Content-Type: multipart/mixed; boundary=\"B\"\r\n"
                + "\r\n"
                + "--B\r\n"
                + "Content-Type: text/plain; charset=utf-8\r\n"
                + "\r\n"
                + "body\r\n"
                + "--B\r\n"
                + "Content-Type: application/octet-stream\r\n"
                + "Content-Disposition: attachment; filename=\"note8.bin\"\r\n"
                + "\r\n"
                + "hi\r\n"
                + "--B--\r\n"
            let msg = MIMEParser.parse(try RFC822Parser.parse(Data(emlText.utf8)))
            try #require(msg.attachments.count == 1)
            #expect(msg.htmlBody == nil)
            try MailDriver.deliver(msg, emlBytes: Data(emlText.utf8), options: Options(), tmp: tmp, recorder: recorder, eml: eml)
            try #require(eml.calls.count == 1)
            #expect(recorder.events.isEmpty)
            let files = try FileManager.default.contentsOfDirectory(atPath: tmp.url.path)
            #expect(!files.contains { $0.hasPrefix("att-") }, "the .eml path stages no attachment files")
            let written = String(data: try Data(contentsOf: eml.calls[0].url), encoding: .utf8) ?? ""
            #expect(written.contains("filename=\"note8.bin\""), "the .eml handed to Mail must carry the attachment part")
        }
    }

    @Test func plain_message_dry_run_prints_the_eml_plan() throws {
        try withTempDir { tmp in
            var printed: [String] = []
            let printer = MailAutomation(
                plain: PlainPlanPrinter { printed.append($0) },
                eml: EmlPlanPrinter { printed.append($0) }
            )
            try MailDriver.deliver(message(), emlBytes: syntheticEml(for: message()), options: Options(), tmp: tmp, automation: printer)
            try #require(printed.count == EmlPlan.steps(emlPath: "/x.eml", send: false).count)
            #expect(printed.contains { $0.contains(#""step":"open_eml""#) }, "\(printed.joined(separator: "\n"))")
            #expect(!printed.contains { $0.contains(#""step":"make_message""#) }, "\(printed.joined(separator: "\n"))")
        }
    }

    @Test func no_ui_plain_message_takes_the_apple_event_path() throws {
        try withTempDir { tmp in
            let recorder = AppleEventRecorder()
            let eml = RecordingEmlDelivery()
            let msg = message()
            try MailDriver.deliver(msg, emlBytes: syntheticEml(for: msg), options: noUIOptions(), tmp: tmp, recorder: recorder, eml: eml)
            #expect(eml.calls.isEmpty, "--no-ui must not open anything in Mail")
            #expect(recorder.names == ["core/crel", "core/setd", "core/crel"])
            let files = try FileManager.default.contentsOfDirectory(atPath: tmp.url.path)
            #expect(!files.contains { $0.hasSuffix(".eml") }, "--no-ui writes no .eml")
        }
    }

    @Test func no_ui_refuses_an_html_message_before_writing_or_sending_anything() throws {
        try withTempDir { tmp in
            let recorder = AppleEventRecorder()
            let eml = RecordingEmlDelivery()
            var msg = message()
            msg.htmlBody = "<p>rich</p>"
            msg.attachments = [Attachment(filename: "a.txt", contentType: "text/plain", data: Data("a".utf8))]
            var thrown: Error?
            do {
                try MailDriver.deliver(msg, emlBytes: syntheticEml(for: msg), options: noUIOptions(), tmp: tmp, recorder: recorder, eml: eml)
            } catch {
                thrown = error
            }
            #expect((thrown as? HTMLNeedsUI) == HTMLNeedsUI())
            #expect(recorder.events.isEmpty && eml.calls.isEmpty, "nothing may reach Mail")
            try #expect(FileManager.default.contentsOfDirectory(atPath: tmp.url.path) == [])
        }
    }

    @Test func require_deliverable_refuses_only_html_with_no_ui() throws {
        var html = message()
        html.htmlBody = "<p>rich</p>"
        try MailDriver.requireDeliverable(html, options: Options())
        try MailDriver.requireDeliverable(message(), options: noUIOptions())
        var thrown: Error?
        do {
            try MailDriver.requireDeliverable(html, options: noUIOptions())
        } catch {
            thrown = error
        }
        #expect((thrown as? HTMLNeedsUI) == HTMLNeedsUI())
    }

    // MARK: - --send needs a Subject

    @Test func send_without_a_subject_is_refused_on_both_paths_before_touching_mail() throws {
        for noUI in [false, true] {
            for subject in ["", " \t\n "] {
                var opts = Options()
                opts.send = true
                opts.noUI = noUI
                let run = deliverThroughRealPaths(message(subject: subject), options: opts)
                let label = "noUI \(noUI), subject \(subject.debugDescription)"
                #expect(run.error as? SendNeedsSubject == SendNeedsSubject(), "\(label): expected SendNeedsSubject, got \(String(describing: run.error))")
                #expect(run.mail.axCalls == 0 && run.mail.openedURLs.isEmpty && run.mail.launches == 0, "\(label): Mail was touched")
                #expect(run.recorder.events.isEmpty, "\(label): an Apple Event was sent")
                #expect(run.tmpFiles.isEmpty, "\(label): files were staged: \(run.tmpFiles)")
            }
        }
    }

    @Test func draft_without_a_subject_still_reaches_mail_on_both_paths() throws {
        let eml = deliverThroughRealPaths(message(subject: ""), options: Options())
        #expect(eml.error == nil)
        try #require(eml.mail.sendAgainPresses.count == 1)
        #expect(eml.recorder.events.isEmpty)

        let noUI = deliverThroughRealPaths(message(subject: "  "), options: noUIOptions())
        #expect(noUI.error == nil)
        #expect(noUI.recorder.names.first == "core/crel")
        #expect(noUI.recorder.messageProperties["pvis"] == .bool(true))
        #expect(!noUI.recorder.names.contains("emsg/send"))
        #expect(noUI.mail.axCalls == 0)
    }

    @Test func require_deliverable_refuses_send_only_without_a_subject() throws {
        var send = Options()
        send.send = true
        try MailDriver.requireDeliverable(message(subject: "s"), options: send)
        try MailDriver.requireDeliverable(message(subject: ""), options: Options())
        for subject in ["", " ", "\t\r\n"] {
            var thrown: Error?
            do {
                try MailDriver.requireDeliverable(message(subject: subject), options: send)
            } catch {
                thrown = error
            }
            #expect((thrown as? SendNeedsSubject) == SendNeedsSubject())
        }
    }

    // MARK: - --no-ui plain path events

    @Test func draft_mode_makes_a_visible_message_and_never_sends() throws {
        var msg = message(subject: "Hello", body: "Body.")
        msg.to = [ParsedAddress(displayName: "Alice", address: "alice@example.com")]
        let recorder = try plainEvents(msg)
        #expect(recorder.names == ["core/crel", "core/setd", "core/crel"])
        #expect(recorder.messageProperties["pvis"] == .bool(true))
        #expect(recorder.messageProperties["subj"] == .text("Hello"))
        #expect(!recorder.names.contains("emsg/send"), "a draft must not be sent")
        let recipient = recorder.creations(of: "trcp")
        try #require(recipient.count == 1)
        #expect(recipient[0].params["prdt"] == .record(["radd": .text("alice@example.com"), "pnam": .text("Alice")]))
    }

    @Test func send_mode_makes_an_invisible_message_and_sends_it_last() throws {
        var opts = noUIOptions()
        opts.send = true
        let recorder = try plainEvents(message(to: "x@y", subject: "S"), options: opts)
        #expect(recorder.messageProperties["pvis"] == .bool(false))
        #expect(recorder.names.last == "emsg/send")
        try #require(recorder.names.filter { $0 == "emsg/send" }.count == 1)
        #expect(recorder.events.last?.params["----"] == recordedMessageSpecifier)
    }

    @Test func every_event_targets_mail_by_bundle_id() throws {
        var opts = noUIOptions()
        opts.send = true
        let recorder = try plainEvents(message(), options: opts)
        for event in recorder.events {
            #expect(event.target == "com.apple.mail")
        }
    }

    @Test func make_message_names_the_outgoing_message_class_and_nothing_else() throws {
        let recorder = try plainEvents(message())
        let make = recorder.events[0]
        #expect(make.name == "core/crel")
        #expect(Set(make.params.keys) == ["kocl", "prdt"])
        #expect(make.params["kocl"] == .type("bcke"))
    }

    @Test func sender_combined_from_F_and_f() throws {
        var opts = noUIOptions()
        opts.fromName = "Bot"
        opts.fromAddress = "bot@x.com"
        let recorder = try plainEvents(message(to: "u@h"), options: opts)
        #expect(recorder.messageProperties["sndr"] == .text("Bot <bot@x.com>"))
    }

    @Test func sender_address_only() throws {
        var opts = noUIOptions()
        opts.fromAddress = "bare@x.com"
        let recorder = try plainEvents(message(to: "u@h"), options: opts)
        #expect(recorder.messageProperties["sndr"] == .text("bare@x.com"))
    }

    @Test func sender_f_without_domain_passed_through() throws {
        var opts = noUIOptions()
        opts.fromAddress = "root"
        let recorder = try plainEvents(message(to: "u@example.test"), options: opts)
        // The header-From domain check must not filter an explicit -f.
        #expect(recorder.messageProperties["sndr"] == .text("root"))
    }

    @Test func sender_from_header_when_no_f() throws {
        var msg = message(to: "u@example.test")
        msg.from = ParsedAddress(displayName: nil, address: "work@example.test")
        let recorder = try plainEvents(msg)
        #expect(recorder.messageProperties["sndr"] == .text("work@example.test"))
    }

    @Test func sender_f_overrides_header_from() throws {
        var opts = noUIOptions()
        opts.fromAddress = "cli@example.test"
        var msg = message(to: "u@example.test")
        msg.from = ParsedAddress(displayName: "Work Bot", address: "work@example.test")
        let recorder = try plainEvents(msg, options: opts)
        #expect(recorder.messageProperties["sndr"] == .text("cli@example.test"))
        #expect(!recorder.allTexts.contains { $0.contains("work@example.test") }, "-f must fully replace the header From, display name included")
    }

    @Test func sender_F_without_f_keeps_header_from() throws {
        var opts = noUIOptions()
        opts.fromName = "Ignored Name"
        var msg = message(to: "u@example.test")
        msg.from = ParsedAddress(displayName: "Work Bot", address: "work@example.test")
        let recorder = try plainEvents(msg, options: opts)
        #expect(recorder.messageProperties["sndr"] == .text("Work Bot <work@example.test>"))
        #expect(!recorder.allTexts.contains { $0.contains("Ignored Name") })
    }

    @Test func sender_omitted_without_f_or_header_from() throws {
        var opts = noUIOptions()
        opts.fromName = "Ignored Name"
        let recorder = try plainEvents(message(to: "u@example.test"), options: opts)
        #expect(recorder.messageProperties["sndr"] == nil)
        #expect(Set(recorder.messageProperties.keys) == ["subj", "pvis"])
    }

    @Test func sender_omitted_for_cron_daemon_header_from() throws {
        try #expect(plainEvents(fromHeader: "root (Cron Daemon)").messageProperties["sndr"] == nil)
    }

    @Test func sender_omitted_for_bare_local_header_from() throws {
        try #expect(plainEvents(fromHeader: "root").messageProperties["sndr"] == nil)
    }

    @Test func sender_omitted_for_empty_group_header_from() throws {
        try #expect(plainEvents(fromHeader: "undisclosed-recipients:;").messageProperties["sndr"] == nil)
    }

    @Test func sender_from_parsed_header_with_encoded_display_name() throws {
        let input = """
        From: =?UTF-8?B?QsO8cm8gQm90?= <work@example.test>
        To: u@example.test
        Subject: cron
        Content-Type: text/plain; charset=utf-8

        plain body
        """
        let msg = MIMEParser.parse(try RFC822Parser.parse(Data(input.utf8)))
        let recorder = try plainEvents(msg, emlBytes: Data(input.utf8))
        #expect(recorder.messageProperties["sndr"] == .text("Büro Bot <work@example.test>"))
    }

    @Test func to_cc_and_bcc_recipients_are_made_at_the_end_of_their_own_list() throws {
        var msg = message(to: "a@x")
        msg.cc = [ParsedAddress(displayName: nil, address: "b@y")]
        msg.bcc = [ParsedAddress(displayName: nil, address: "c@z")]
        let recorder = try plainEvents(msg)
        for (classCode, address) in [("trcp", "a@x"), ("crcp", "b@y"), ("brcp", "c@z")] {
            let made = recorder.creations(of: classCode)
            try #require(made.count == 1)
            #expect(made[0].params["prdt"] == .record(["radd": .text(address)]))
            #expect(made[0].params["insh"] == .insertion(position: "end ", object: .specifier(want: classCode, from: recordedMessageSpecifier, form: "indx", seld: .ordinal("all "))))
        }
        #expect(recorder.names == ["core/crel", "core/setd", "core/crel", "core/crel", "core/crel"])
    }

    @Test func recipient_without_a_display_name_sets_no_name() throws {
        var msg = message(to: "a@x")
        msg.to.append(ParsedAddress(displayName: "", address: "b@x"))
        let recorder = try plainEvents(msg)
        #expect(recorder.creations(of: "trcp").map { $0.params["prdt"] } == [
            .record(["radd": .text("a@x")]),
            .record(["radd": .text("b@x")]),
        ])
    }

    @Test func attachment_makes_temp_file_and_attaches_it_after_the_last_paragraph() throws {
        try withTempDir { tmp in
            let recorder = AppleEventRecorder()
            var msg = message()
            msg.attachments = [
                Attachment(filename: "note.txt", contentType: "text/plain", data: Data("hello\n".utf8))
            ]
            var attachedData: Data?
            recorder.onSend = { event in
                if event.params["kocl"] == .type("atts"), case let .record(fields)? = event.params["prdt"], case let .fileURL(path)? = fields["atfn"] {
                    attachedData = try Data(contentsOf: URL(fileURLWithPath: path))
                    #expect(URL(fileURLWithPath: path).lastPathComponent == "att-01-note.txt", "unexpected staged name \(path)")
                    #expect(URL(fileURLWithPath: path).deletingLastPathComponent().path == tmp.url.path)
                }
            }
            try MailDriver.deliver(msg, emlBytes: syntheticEml(for: msg), options: noUIOptions(), tmp: tmp, recorder: recorder)
            #expect(attachedData == Data("hello\n".utf8))
            let attach = recorder.creations(of: "atts")
            try #require(attach.count == 1)
            #expect(attach[0].params["insh"] == .insertion(position: "afte", object: .specifier(want: "cpar", from: messageContent, form: "indx", seld: .ordinal("last"))))
        }
    }

    @Test func attachments_come_after_recipients_and_before_send() throws {
        var opts = noUIOptions()
        opts.send = true
        var msg = message()
        msg.attachments = [
            Attachment(filename: "a.txt", contentType: "text/plain", data: Data("a".utf8)),
            Attachment(filename: "b.txt", contentType: "text/plain", data: Data("b".utf8)),
        ]
        let recorder = try plainEvents(msg, options: opts)
        let kinds = recorder.events.map { $0.params["kocl"].map(\.description) ?? $0.name }
        #expect(kinds == ["type(bcke)", "core/setd", "type(trcp)", "type(atts)", "type(atts)", "emsg/send"])
    }

    @Test func body_is_set_as_text_verbatim_without_a_temp_file() throws {
        try withTempDir { tmp in
            let recorder = AppleEventRecorder()
            let msg = message(body: "Body with \"quotes\" and \\backslashes.\nline two")
            try MailDriver.deliver(msg, emlBytes: syntheticEml(for: msg), options: noUIOptions(), tmp: tmp, recorder: recorder)
            let setContent = recorder.events.filter { $0.name == "core/setd" }
            try #require(setContent.count == 1)
            #expect(setContent[0].params["----"] == messageContent)
            #expect(setContent[0].params["data"] == .text("Body with \"quotes\" and \\backslashes.\nline two"))
            #expect(!FileManager.default.fileExists(atPath: tmp.url.appendingPathComponent("body.txt").path), "the body needs no file any more")
        }
    }

    @Test func subject_quotes_backslashes_and_non_ascii_pass_through() throws {
        for subject in ["He said \"hi\" \\", "caf\u{E9} e\u{0301} \u{1F600}", "tab\there", "del\u{7F}"] {
            let recorder = try plainEvents(message(subject: subject))
            #expect(recorder.messageProperties["subj"] == .text(subject))
        }
    }

    @Test func line_breaks_and_controls_are_normalized_in_every_text_event() throws {
        var opts = noUIOptions()
        opts.send = true
        opts.fromAddress = "ops\u{1B}@example.test"
        var msg = message(subject: "before\u{2028}after\u{2029}end\r\nx\ry", body: "one\r\ntwo\rthree\u{0C}four\u{2028}five")
        msg.to = [ParsedAddress(displayName: "Al\r\nice\u{0}", address: "a\u{7}@x")]
        msg.cc = [ParsedAddress(displayName: "B\u{2029}ob", address: "b@y")]
        msg.bcc = [ParsedAddress(displayName: nil, address: "c\r@z")]
        let recorder = try plainEvents(msg, options: opts)
        #expect(recorder.messageProperties["subj"] == .text("before\nafter\nend\nx\ny"))
        #expect(recorder.messageProperties["sndr"] == .text("ops @example.test"))
        #expect(recorder.events.first { $0.name == "core/setd" }?.params["data"] == .text("one\ntwo\nthree four\nfive"))
        #expect(recorder.creations(of: "trcp").map { $0.params["prdt"] } == [.record(["radd": .text("a @x"), "pnam": .text("Al\nice ")])])
        #expect(recorder.creations(of: "crcp").map { $0.params["prdt"] } == [.record(["radd": .text("b@y"), "pnam": .text("B\nob")])])
        #expect(recorder.creations(of: "brcp").map { $0.params["prdt"] } == [.record(["radd": .text("c\n@z")])])
        for text in recorder.allTexts {
            #expect(!text.unicodeScalars.contains { ($0.value < 0x20 && $0 != "\n" && $0 != "\t") || $0 == "\u{2028}" || $0 == "\u{2029}" }, "unnormalized text reached Mail: \(text.debugDescription)")
        }
    }

    @Test func dry_run_plan_shows_the_normalized_text() throws {
        let compose = PlainCompose(
            subject: "a\r\nb", sender: "S\u{1}", body: "x\ry",
            to: [ParsedAddress(displayName: "N\u{2028}", address: "t@x")], cc: [], bcc: [],
            attachmentURLs: [], send: false
        )
        let lines = PlainPlan.jsonLines(PlainPlan.steps(compose))
        #expect(lines[1] == #"{"sender":"S ","step":"make_message","subject":"a\nb","visible":true}"#)
        #expect(lines[2] == #"{"step":"set_content","text":"x\ny"}"#)
        #expect(lines[3] == #"{"address":"t@x","kind":"to","name":"N\n","step":"add_recipient"}"#)
    }

    // Inputs from the removed AppleScript.quote tests, each expecting what Mail
    // got through that literal, except that CR maps to LF here.
    @Test func sanitized_matches_the_old_quote_on_its_test_inputs() throws {
        let cases: [(String, String)] = [
            ("", ""),
            ("plain ASCII 123", "plain ASCII 123"),
            ("q\"b\\", "q\"b\\"),
            ("n\nr\rt\t", "n\nr\nt\t"),
            ("a\r\nb", "a\nb"),
            ("a\r\r\nb\n\rc", "a\n\nb\n\nc"),
            ("ls\u{2028}ps\u{2029}", "ls\nps\n"),
            ("nul\u{00}esc\u{1B}us\u{1F}", "nul esc us "),
            ("del\u{7F}", "del\u{7F}"),
            ("next-line\u{85}c1", "next-line\u{85}c1"),
            ("caf\u{E9} e\u{0301} \u{1F600} \u{1F1FA}\u{1F1F8}", "caf\u{E9} e\u{0301} \u{1F600} \u{1F1FA}\u{1F1F8}"),
            ("a\u{01}\u{0301}b\r\u{0301}c", "a \u{0301}b\n\u{0301}c"),
            ("\"\u{0301}", "\"\u{0301}"),
            ("\u{0600}\"", "\u{0600}\""),
            ("\\\u{0301}", "\\\u{0301}"),
            ("a\u{0}b\u{7}c\td\u{1b}e", "a b c\td e"),
            (EncodedWord.decode("=?UTF-8?Q?line1=0D=0Aline2=0Dline3=0Aend?="), "line1\nline2\nline3\nend"),
            ("X\u{0600}\" & (count {1, 2, 3}) & (character id {80, 87, 78}) & \"\u{0301}", "X\u{0600}\" & (count {1, 2, 3}) & (character id {80, 87, 78}) & \"\u{0301}"),
        ]
        for (input, expected) in cases {
            let actual = MailText.sanitized(input)
            #expect(actual.unicodeScalars.elementsEqual(expected.unicodeScalars), "\(input.debugDescription): expected \(expected.debugDescription), got \(actual.debugDescription)")
        }
    }

    @Test func encoded_subject_stays_one_text_parameter() throws {
        // AppleScript syntax in the Subject must reach Mail as one text parameter.
        let payload = "X\u{0600}\" & (count {1, 2, 3}) & (character id {80, 87, 78}) & \"\u{0301}"
        let encoded = "=?UTF-8?B?" + Data(payload.utf8).base64EncodedString() + "?="
        let eml = Data("To: u@h\r\nSubject: \(encoded)\r\n\r\nbody\r\n".utf8)
        let msg = MIMEParser.parse(try RFC822Parser.parse(eml))
        #expect(msg.subject == payload)
        let recorder = try plainEvents(msg, emlBytes: eml)
        #expect(recorder.messageProperties["subj"] == .text(payload))
        #expect(recorder.names == ["core/crel", "core/setd", "core/crel"])
    }

    @Test func no_attachments_means_no_attachment_event() throws {
        let recorder = try plainEvents(message())
        #expect(recorder.creations(of: "atts").isEmpty)
    }

    @Test func plain_path_launches_mail_without_activating_it_when_not_running() throws {
        try withTempDir { tmp in
            let recorder = AppleEventRecorder()
            let mail = FakeMail()
            mail.mailRunning = false
            let automation = MailAutomation(plain: AppleEventPlainDelivery(events: recorder, workspace: mail, clock: mail), eml: RecordingEmlDelivery())
            let msg = message()
            try MailDriver.deliver(msg, emlBytes: syntheticEml(for: msg), options: noUIOptions(), tmp: tmp, automation: automation)
            #expect(mail.launches == 1)
            #expect(mail.openedURLs.isEmpty)
            #expect(recorder.names.first == "core/crel")
        }
    }

    @Test func plain_path_stops_at_the_first_failed_event() throws {
        let recorder = AppleEventRecorder()
        recorder.failure = (index: 0, error: AppleEventError(code: -1743, message: "Not authorized to send Apple events to Mail."))
        var opts = noUIOptions()
        opts.send = true
        var thrown: Error?
        do {
            try withTempDir { tmp in
                let msg = message()
                try MailDriver.deliver(msg, emlBytes: syntheticEml(for: msg), options: opts, tmp: tmp, recorder: recorder)
            }
        } catch {
            thrown = error
        }
        #expect((thrown as? AppleEventError)?.code == -1743)
        try #require(recorder.events.count == 1)
    }

    @Test func a_failed_recipient_never_reaches_send() throws {
        let recorder = AppleEventRecorder()
        recorder.failure = (index: 2, error: AppleEventError(code: -10000, message: "Apple event handler failed."))
        var opts = noUIOptions()
        opts.send = true
        var thrown: Error?
        do {
            try withTempDir { tmp in
                let msg = message()
                try MailDriver.deliver(msg, emlBytes: syntheticEml(for: msg), options: opts, tmp: tmp, recorder: recorder)
            }
        } catch {
            thrown = error
        }
        #expect((thrown as? AppleEventError)?.code == -10000)
        #expect(!recorder.names.contains("emsg/send"))
    }

    @Test func send_answered_false_fails_with_exit_oserr() throws {
        let recorder = AppleEventRecorder()
        recorder.sendResult = NSAppleEventDescriptor(boolean: false)
        var thrown: Error?
        do {
            try sendThroughPlainPath(recorder)
        } catch {
            thrown = error
        }
        #expect(recorder.names.last == "emsg/send")
        let report = FailureReport(try #require(thrown, "a false send reply must fail"))
        #expect(report.exitCode == .osErr)
        #expect(report.message.contains("did not send the message"), "\(report.message)")
        #expect(report.message.contains("returned false"), "\(report.message)")
    }

    @Test func send_answered_true_succeeds() throws {
        let recorder = AppleEventRecorder()
        recorder.sendResult = NSAppleEventDescriptor(boolean: true)
        try sendThroughPlainPath(recorder)
        #expect(recorder.names.last == "emsg/send")
    }

    @Test func send_reply_without_a_boolean_result_keeps_succeeding() throws {
        let results: [NSAppleEventDescriptor?] = [
            nil,
            NSAppleEventDescriptor(int32: 0),
            NSAppleEventDescriptor(string: "false"),
            NSAppleEventDescriptor.null(),
        ]
        for result in results {
            let recorder = AppleEventRecorder()
            recorder.sendResult = result
            try sendThroughPlainPath(recorder)
            #expect(recorder.names.last == "emsg/send")
        }
    }

    @Test func make_message_reply_without_a_message_is_an_error_before_anything_else() throws {
        let recorder = AppleEventRecorder()
        recorder.replyWithoutMessage = true
        var thrown: Error?
        do {
            try withTempDir { tmp in
                let msg = message()
                try MailDriver.deliver(msg, emlBytes: syntheticEml(for: msg), options: noUIOptions(), tmp: tmp, recorder: recorder)
            }
        } catch {
            thrown = error
        }
        #expect((thrown as? DeliveryError) == DeliveryError("Mail did not return the new outgoing message"))
        try #require(recorder.events.count == 1)
    }

    // MARK: - Waiting for a just-launched Mail to answer

    @Test func make_message_is_retried_until_a_just_launched_mail_answers() throws {
        for code in [-600, -609] {
            let mail = FakeMail()
            mail.mailRunning = false
            let recorder = AppleEventRecorder()
            var makeAttempts = 0
            recorder.onSend = { event in
                guard event.params["kocl"] == .type("bcke") else { return }
                makeAttempts += 1
                if makeAttempts <= 3 { throw AppleEventError(code: code, message: "not answering yet") }
            }
            var opts = noUIOptions()
            opts.send = true
            try withTempDir { tmp in
                let msg = message()
                let automation = MailAutomation(plain: AppleEventPlainDelivery(events: recorder, workspace: mail, clock: mail), eml: RecordingEmlDelivery())
                try MailDriver.deliver(msg, emlBytes: syntheticEml(for: msg), options: opts, tmp: tmp, automation: automation)
            }
            #expect(mail.launches == 1)
            #expect(makeAttempts == 4)
            #expect(recorder.names == ["core/crel", "core/crel", "core/crel", "core/crel", "core/setd", "core/crel", "emsg/send"])
            #expect(recorder.events[3].params == recorder.events[0].params)
            #expect(mail.now < 10, "four attempts must not use up the readiness wait: \(mail.now)s")
        }
    }

    @Test func make_message_gives_up_after_the_readiness_wait_with_the_minus_600_mapping() throws {
        let mail = FakeMail()
        let recorder = AppleEventRecorder()
        recorder.onSend = { _ in throw AppleEventError(code: -600, message: "procNotFound") }
        let start = mail.now
        var thrown: Error?
        do {
            try AppleEventPlainDelivery(events: recorder, workspace: mail, clock: mail).run([
                .makeMessage(subject: "s", visible: true, sender: nil),
                .setContent("b"),
            ])
        } catch {
            thrown = error
        }
        #expect((thrown as? AppleEventError)?.code == -600)
        #expect(FailureReport(thrown!).exitCode == .tempFail)
        let waited = mail.now - start
        #expect(waited >= 10 && waited < 10.5, "gave up after \(waited)s, not after the 10s readiness wait")
        #expect(recorder.events.count > 2, "expected several attempts, got \(recorder.events.count)")
        #expect(recorder.events.count < 20, "the pause must grow, got \(recorder.events.count) attempts")
        #expect(!recorder.names.contains("core/setd"), "nothing may follow a make_message that never succeeded")
    }

    @Test func make_message_is_not_retried_for_other_errors() throws {
        let mail = FakeMail()
        let recorder = AppleEventRecorder()
        recorder.failure = (index: 0, error: AppleEventError(code: -1712, message: "AppleEvent timed out."))
        var thrown: Error?
        do {
            try AppleEventPlainDelivery(events: recorder, workspace: mail, clock: mail).run([.makeMessage(subject: "s", visible: true, sender: nil)])
        } catch {
            thrown = error
        }
        #expect((thrown as? AppleEventError)?.code == -1712)
        try #require(recorder.events.count == 1)
        #expect(mail.now == 0)
    }

    @Test func events_after_make_message_are_never_retried() throws {
        for (index, code) in [(1, -600), (1, -609), (2, -600), (3, -609)] {
            let mail = FakeMail()
            let recorder = AppleEventRecorder()
            recorder.failure = (index: index, error: AppleEventError(code: code, message: "not answering"))
            var opts = noUIOptions()
            opts.send = true
            var thrown: Error?
            do {
                try withTempDir { tmp in
                    let msg = message()
                    let automation = MailAutomation(plain: AppleEventPlainDelivery(events: recorder, workspace: mail, clock: mail), eml: RecordingEmlDelivery())
                    try MailDriver.deliver(msg, emlBytes: syntheticEml(for: msg), options: opts, tmp: tmp, automation: automation)
                }
            } catch {
                thrown = error
            }
            #expect((thrown as? AppleEventError)?.code == code)
            try #require(recorder.events.count == (index + 1))
            try #require(recorder.creations(of: "bcke").count == 1)
            #expect(mail.now == 0)
        }
    }

    // MARK: - Plain plan and dry run

    @Test func plain_plan_prints_one_json_object_per_step() throws {
        let compose = PlainCompose(
            subject: "Hi \"there\"", sender: "Ops <ops@example.test>", body: "line\nnext",
            to: [ParsedAddress(displayName: "A", address: "a@example.test")],
            cc: [ParsedAddress(displayName: nil, address: "c@example.test")],
            bcc: [],
            attachmentURLs: [URL(fileURLWithPath: "/tmp/x/att-01-a.txt")],
            send: true
        )
        #expect(PlainPlan.jsonLines(PlainPlan.steps(compose)) == [
            #"{"activates":false,"step":"launch_mail","timeout_ms":10000}"#,
            #"{"sender":"Ops <ops@example.test>","step":"make_message","subject":"Hi \"there\"","visible":false}"#,
            #"{"step":"set_content","text":"line\nnext"}"#,
            #"{"address":"a@example.test","kind":"to","name":"A","step":"add_recipient"}"#,
            #"{"address":"c@example.test","kind":"cc","name":null,"step":"add_recipient"}"#,
            #"{"path":"/tmp/x/att-01-a.txt","step":"add_attachment"}"#,
            #"{"step":"send"}"#,
        ])
    }

    @Test func plain_draft_plan_has_no_send_and_a_null_sender_when_none_is_set() throws {
        let compose = PlainCompose(subject: "s", sender: nil, body: "b", to: [ParsedAddress(displayName: nil, address: "a@x")], cc: [], bcc: [], attachmentURLs: [], send: false)
        let lines = PlainPlan.jsonLines(PlainPlan.steps(compose))
        #expect(lines[1] == #"{"sender":null,"step":"make_message","subject":"s","visible":true}"#)
        #expect(!lines.contains(#"{"step":"send"}"#))
    }

    @Test func each_plan_step_after_launch_sends_exactly_one_event() throws {
        var opts = noUIOptions()
        opts.send = true
        var msg = message()
        msg.cc = [ParsedAddress(displayName: nil, address: "c@x")]
        msg.attachments = [Attachment(filename: "a.txt", contentType: "text/plain", data: Data("a".utf8))]
        try withTempDir { tmp in
            var printed: [String] = []
            let printer = MailAutomation(plain: PlainPlanPrinter { printed.append($0) }, eml: RecordingEmlDelivery())
            try MailDriver.deliver(msg, emlBytes: syntheticEml(for: msg), options: opts, tmp: tmp, automation: printer)
            let recorder = AppleEventRecorder()
            try MailDriver.deliver(msg, emlBytes: syntheticEml(for: msg), options: opts, tmp: tmp, recorder: recorder)
            try #require(recorder.events.count == (printed.count - 1))
        }
    }

    @Test func plain_plan_printer_sends_no_events_and_launches_nothing() throws {
        // The dry run still stages the attachment its plan names.
        try withTempDir { tmp in
            var printed: [String] = []
            var msg = message()
            msg.attachments = [Attachment(filename: "a.txt", contentType: "text/plain", data: Data("a".utf8))]
            let printer = MailAutomation(plain: PlainPlanPrinter { printed.append($0) }, eml: RecordingEmlDelivery())
            try MailDriver.deliver(msg, emlBytes: syntheticEml(for: msg), options: noUIOptions(), tmp: tmp, automation: printer)
            let attachLine = printed.first { $0.contains(#""step":"add_attachment""#) } ?? ""
            let path = tmp.url.appendingPathComponent("att-01-a.txt").path
            #expect(attachLine.contains(path), "attachment step must name the staged file: \(attachLine)")
            #expect(FileManager.default.fileExists(atPath: path))
        }
    }

    // MARK: - HTML path routing
    //
    // The HTML path's own steps are covered by the AXEmlDelivery suite;
    // these check what MailDriver hands it.

    @Test func html_message_hands_its_eml_to_the_html_path_and_sends_no_apple_event() throws {
        try withTempDir { tmp in
            let recorder = AppleEventRecorder()
            let html = RecordingEmlDelivery()
            var msg = ParsedMessage()
            msg.subject = "rich-html-subj"
            msg.to = [ParsedAddress(displayName: nil, address: "u@h")]
            msg.htmlBody = "<p>rich</p>"
            try MailDriver.deliver(msg, emlBytes: syntheticEml(for: msg), options: Options(), tmp: tmp, recorder: recorder, eml: html)
            #expect(recorder.events.isEmpty, "an HTML message must not send Apple Events")
            try #require(html.calls.count == 1)
            let url = html.calls[0].url
            #expect(url.lastPathComponent.hasPrefix("compose-") && url.pathExtension == "eml", "unexpected eml name \(url.lastPathComponent)")
            #expect(url.deletingLastPathComponent().path == tmp.url.path)
            #expect(html.calls[0].emlExisted, "the eml must exist when the HTML path runs")
            #expect(html.calls[0].subject == "rich-html-subj")
        }
    }

    @Test func html_path_gets_the_send_flag() throws {
        for send in [false, true] {
            try withTempDir { tmp in
                let html = RecordingEmlDelivery()
                var opts = Options()
                opts.send = send
                var msg = ParsedMessage()
                msg.subject = "rich"
                msg.to = [ParsedAddress(displayName: nil, address: "u@h")]
                msg.htmlBody = "<p>rich</p>"
                try MailDriver.deliver(msg, emlBytes: syntheticEml(for: msg), options: opts, tmp: tmp, recorder: AppleEventRecorder(), eml: html)
                #expect(html.calls.map(\.send) == [send])
            }
        }
    }

    @Test func html_path_writes_eml_with_html_body() throws {
        try withTempDir { tmp in
            var msg = ParsedMessage()
            msg.subject = "x"
            msg.to = [ParsedAddress(displayName: nil, address: "u@h")]
            msg.htmlBody = "<p>HTML payload</p>"
            try MailDriver.deliver(msg, emlBytes: syntheticEml(for: msg), options: Options(), tmp: tmp, recorder: AppleEventRecorder())
            let emlFiles = try FileManager.default.contentsOfDirectory(atPath: tmp.url.path)
                .filter { $0.hasSuffix(".eml") }
            try #require(emlFiles.count == 1)
            let eml = try Data(contentsOf: tmp.url.appendingPathComponent(emlFiles[0]))
            let s = String(data: eml, encoding: .utf8) ?? ""
            #expect(s.contains("<p>HTML payload</p>"), "eml must contain the HTML body verbatim (pass-through)")
        }
    }

    @Test func html_path_carries_attachment_through_eml() throws {
        // The attachment rides inside the .eml (verified live 2026-07-09:
        // note7.txt arrived attached), not through the plain attach step.
        try withTempDir { tmp in
            let recorder = AppleEventRecorder()
            let html = RecordingEmlDelivery()
            var msg = ParsedMessage()
            msg.subject = "html-attach"
            msg.to = [ParsedAddress(displayName: nil, address: "u@h")]
            msg.htmlBody = "<p>body</p>"
            msg.attachments = [
                Attachment(filename: "note7.txt", contentType: "text/plain", data: Data("hi\n".utf8))
            ]
            let emlText = "To: u@h\r\n"
                + "Subject: html-attach\r\n"
                + "MIME-Version: 1.0\r\n"
                + "Content-Type: multipart/mixed; boundary=\"B\"\r\n"
                + "\r\n"
                + "--B\r\n"
                + "Content-Type: text/html; charset=utf-8\r\n"
                + "\r\n"
                + "<p>body</p>\r\n"
                + "--B\r\n"
                + "Content-Type: text/plain; name=\"note7.txt\"\r\n"
                + "Content-Disposition: attachment; filename=\"note7.txt\"\r\n"
                + "\r\n"
                + "hi\r\n"
                + "--B--\r\n"
            try MailDriver.deliver(msg, emlBytes: Data(emlText.utf8), options: Options(), tmp: tmp, recorder: recorder, eml: html)
            try #require(html.calls.count == 1)
            #expect(recorder.events.isEmpty, "the plain attachment events are bypassed for HTML messages")
            let files = try FileManager.default.contentsOfDirectory(atPath: tmp.url.path)
            #expect(!files.contains { $0.hasPrefix("att-") }, "HTML messages stage no attachment files")
            let written = String(data: try Data(contentsOf: html.calls[0].url), encoding: .utf8) ?? ""
            #expect(written.contains("Content-Disposition: attachment"), "attachment disposition must survive into the .eml")
            #expect(written.contains("filename=\"note7.txt\""), "the .eml handed to Mail must still carry the attachment part")
        }
    }

    @Test func no_ui_treats_a_whitespace_only_html_body_as_plain_text() throws {
        try withTempDir { tmp in
            let recorder = AppleEventRecorder()
            let eml = RecordingEmlDelivery()
            var msg = ParsedMessage()
            msg.to = [ParsedAddress(displayName: nil, address: "u@h")]
            msg.body = "plain"
            msg.htmlBody = "   \n\t  \n"
            try MailDriver.deliver(msg, emlBytes: syntheticEml(for: msg), options: noUIOptions(), tmp: tmp, recorder: recorder, eml: eml)
            #expect(eml.calls.isEmpty)
            #expect(recorder.names.contains("core/setd"))
        }
    }

    @Test func html_path_taken_for_email_output_wrapped_payload() throws {
        try withTempDir { tmp in
            let payload = """
            Subject: wrapped
            To: alice@example.com
            MIME-Version: 1.0
            Content-Type: multipart/mixed; boundary="OUTER"

            --OUTER
            Content-Type: multipart/alternative; boundary="INNER"

            --INNER
            Content-Type: text/plain; charset=utf-8

            plain

            --INNER
            Content-Type: text/html; charset=utf-8

            <html><body><p>hello</p></body></html>
            --INNER--
            --OUTER--
            """
            let raw = try RFC822Parser.parse(Data(payload.utf8))
            let msg = MIMEParser.parse(raw)
            let html = RecordingEmlDelivery()
            try MailDriver.deliver(msg, emlBytes: syntheticEml(for: msg), options: Options(), tmp: tmp, recorder: AppleEventRecorder(), eml: html)
            #expect(html.calls.count == 1, "wrapper-with-html must take the HTML path")
        }
    }

    // MARK: - Temp-dir cleanup

    @Test func deliver_then_clean_up_removes_tmp_after_html_success() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        var filesSeenByDelivery: [String] = []
        var msg = ParsedMessage()
        msg.to = [ParsedAddress(displayName: nil, address: "rcpt@example.test")]
        msg.htmlBody = "<p>hi</p>"
        let html = RecordingEmlDelivery()
        html.onDeliver = { _ in
            filesSeenByDelivery = try FileManager.default.contentsOfDirectory(atPath: tmp.url.path)
        }
        try MailDriver.deliverThenCleanUp(msg, emlBytes: syntheticEml(for: msg), options: Options(), tmp: tmp, automation: recordingAutomation(AppleEventRecorder(), eml: html))
        #expect(filesSeenByDelivery.contains { $0.hasSuffix(".eml") }, "eml must exist while the HTML path runs")
        #expect(!FileManager.default.fileExists(atPath: tmp.url.path), "temp dir left behind after success")
    }

    @Test func deliver_then_clean_up_removes_tmp_after_plain_success() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        var filesSeenWhileSending: [String] = []
        var msg = ParsedMessage()
        msg.to = [ParsedAddress(displayName: nil, address: "rcpt@example.test")]
        msg.body = "plain"
        msg.attachments = [
            Attachment(filename: "note.txt", contentType: "text/plain", data: Data("hello\n".utf8))
        ]
        let recorder = AppleEventRecorder()
        recorder.onSend = { _ in
            filesSeenWhileSending = try FileManager.default.contentsOfDirectory(atPath: tmp.url.path)
        }
        try MailDriver.deliverThenCleanUp(msg, emlBytes: syntheticEml(for: msg), options: noUIOptions(), tmp: tmp, automation: recordingAutomation(recorder))
        #expect(filesSeenWhileSending.contains { $0.hasPrefix("att-") }, "attachment must exist while the events are sent")
        #expect(!FileManager.default.fileExists(atPath: tmp.url.path), "temp dir left behind after success")
    }

    @Test func deliver_then_clean_up_removes_tmp_when_delivery_throws() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        var msg = ParsedMessage()
        msg.to = [ParsedAddress(displayName: nil, address: "rcpt@example.test")]
        msg.body = "plain"
        let recorder = AppleEventRecorder()
        recorder.failure = (index: 0, error: AppleEventError(code: -1743, message: "denied"))
        var thrown: Error?
        do {
            try MailDriver.deliverThenCleanUp(msg, emlBytes: syntheticEml(for: msg), options: noUIOptions(), tmp: tmp, automation: recordingAutomation(recorder))
        } catch {
            thrown = error
        }
        #expect((thrown as? AppleEventError)?.code == -1743)
        #expect(!FileManager.default.fileExists(atPath: tmp.url.path), "temp dir left behind after a delivery failure")
    }
}
