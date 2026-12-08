import Foundation
import SendmailCore
import Testing

private let sampleRaw: RawMessage = {
    let bytes = Data("""
    Subject: hi
    From: orig@host
    To: original@to
    Cc: original@cc
    MIME-Version: 1.0
    Content-Type: text/plain; charset=utf-8

    body line one
    body line two
    """.utf8)
    return try! RFC822Parser.parse(bytes)
}()

@Suite struct EmlBuilderTests {
    @Test func passes_body_bytes_through_verbatim() throws {
        var msg = ParsedMessage()
        msg.to = [ParsedAddress(displayName: nil, address: "a@b")]
        let out = EmlBuilder.buildEml(raw: sampleRaw, finalRecipients: msg, options: Options())
        let s = String(data: out, encoding: .utf8) ?? ""
        #expect(s.contains("body line one\nbody line two"))
    }

    @Test func long_header_lines_are_folded_within_998_octets() throws {
        let references = (0..<40).map { "<message-id-\($0).1234567890@mail.example.test>" }
        let source = try RFC822Parser.parse(Data(
            "Subject: hi\nReferences: \(references.joined(separator: "\n "))\nContent-Type: text/plain\n\nbody\n".utf8
        ))
        var msg = ParsedMessage()
        msg.to = (0..<40).map { ParsedAddress(displayName: "Recipient \($0)", address: "recipient-\($0)@example.test") }
        let out = EmlBuilder.buildEml(raw: source, finalRecipients: msg, options: Options())
        let headerSection = String(decoding: out, as: UTF8.self).components(separatedBy: "\r\n\r\n")[0]
        for line in headerSection.components(separatedBy: "\r\n") {
            #expect(line.utf8.count <= 998, "line of \(line.utf8.count) octets: \(line.prefix(40))...")
        }
        let reparsed = try RFC822Parser.parse(out)
        #expect(reparsed.value(for: "References") == references.joined(separator: " "))
        let reparsedTo = AddressParser.parse(reparsed.value(for: "To") ?? "")
        #expect(reparsedTo.map(\.address) == msg.to.map(\.address))
        #expect(reparsedTo.map(\.displayName) == msg.to.map(\.displayName))
    }

    @Test func replaces_to_with_finalized_recipients() throws {
        var msg = ParsedMessage()
        msg.to = [ParsedAddress(displayName: nil, address: "new@to")]
        let out = EmlBuilder.buildEml(raw: sampleRaw, finalRecipients: msg, options: Options())
        let s = String(data: out, encoding: .utf8) ?? ""
        #expect(s.contains("To: new@to"))
        #expect(!s.contains("To: original@to"), "old To should be stripped")
    }

    @Test func strips_cc_when_finalized_cc_is_empty() throws {
        var msg = ParsedMessage()
        msg.to = [ParsedAddress(displayName: nil, address: "a@b")]
        let out = EmlBuilder.buildEml(raw: sampleRaw, finalRecipients: msg, options: Options())
        let s = String(data: out, encoding: .utf8) ?? ""
        #expect(!s.contains("Cc:"), "Cc must be stripped when finalRecipients.cc is empty")
    }

    @Test func from_override_replaces_existing_From() throws {
        var msg = ParsedMessage()
        msg.to = [ParsedAddress(displayName: nil, address: "a@b")]
        var opts = Options()
        opts.fromAddress = "new@from"
        let out = EmlBuilder.buildEml(raw: sampleRaw, finalRecipients: msg, options: opts)
        let s = String(data: out, encoding: .utf8) ?? ""
        #expect(s.contains("From: new@from"))
        #expect(!s.contains("From: orig@host"))
    }

    @Test func from_with_name_uses_name_address_format() throws {
        var msg = ParsedMessage()
        msg.to = [ParsedAddress(displayName: nil, address: "a@b")]
        var opts = Options()
        opts.fromAddress = "bot@x.com"
        opts.fromName = "Build Bot"
        let out = EmlBuilder.buildEml(raw: sampleRaw, finalRecipients: msg, options: opts)
        let s = String(data: out, encoding: .utf8) ?? ""
        #expect(s.contains("From: Build Bot <bot@x.com>"))
    }

    @Test func no_from_override_preserves_original() throws {
        var msg = ParsedMessage()
        msg.to = [ParsedAddress(displayName: nil, address: "a@b")]
        let out = EmlBuilder.buildEml(raw: sampleRaw, finalRecipients: msg, options: Options())
        let s = String(data: out, encoding: .utf8) ?? ""
        #expect(s.contains("From: orig@host"))
    }

    @Test func F_without_f_leaves_header_From_unchanged() throws {
        let raw = try RFC822Parser.parse(Data("""
        From: "Work Bot" <work@example.test>
        To: u@example.test
        Content-Type: text/plain

        body
        """.utf8))
        var msg = ParsedMessage()
        msg.to = [ParsedAddress(displayName: nil, address: "u@example.test")]
        var opts = Options()
        opts.fromName = "Ignored Name"
        let out = EmlBuilder.buildEml(raw: raw, finalRecipients: msg, options: opts)
        let s = String(data: out, encoding: .utf8) ?? ""
        #expect(s.contains("From: \"Work Bot\" <work@example.test>\r\n"))
        #expect(!s.contains("Ignored Name"))
    }

    @Test func headers_use_crlf_line_endings() throws {
        var msg = ParsedMessage()
        msg.to = [ParsedAddress(displayName: nil, address: "a@b")]
        let out = EmlBuilder.buildEml(raw: sampleRaw, finalRecipients: msg, options: Options())
        let s = String(data: out, encoding: .utf8) ?? ""
        #expect(s.contains("To: a@b\r\n"))
        #expect(s.contains("\r\n\r\nbody line one"), "header/body separator must be a blank CRLF line")
    }

    @Test func shared_mailbox_formatting_matches_plain_sender() throws {
        var opts = Options()
        opts.fromName = "Build Bot"
        opts.fromAddress = "bot@x.com"
        var msg = ParsedMessage()
        msg.to = [ParsedAddress(displayName: nil, address: "a@b")]
        let out = EmlBuilder.buildEml(raw: sampleRaw, finalRecipients: msg, options: opts)
        let eml = String(data: out, encoding: .utf8) ?? ""
        #expect(eml.contains("From: Build Bot <bot@x.com>"))
        var plain = ParsedMessage()
        plain.to = [ParsedAddress(displayName: nil, address: "a@b")]
        plain.body = "hi"
        try #expect(plainSender(plain, options: opts) == "Build Bot <bot@x.com>")
        var withCc = ParsedMessage()
        withCc.to = [ParsedAddress(displayName: "Alice A", address: "alice@x")]
        let out2 = EmlBuilder.buildEml(raw: sampleRaw, finalRecipients: withCc, options: Options())
        let eml2 = String(data: out2, encoding: .utf8) ?? ""
        #expect(eml2.contains("To: Alice A <alice@x>"))
    }

    @Test func crlf_in_display_name_does_not_inject_header() throws {
        var msg = ParsedMessage()
        msg.to = [ParsedAddress(displayName: "Alice\r\nBcc: evil@x", address: "a@b")]
        let out = EmlBuilder.buildEml(raw: sampleRaw, finalRecipients: msg, options: Options())
        let s = String(data: out, encoding: .utf8) ?? ""
        let headerBlock = s.components(separatedBy: "\r\n\r\n").first ?? s
        let headerLines = headerBlock.components(separatedBy: "\r\n")
        #expect(!headerLines.contains { $0.hasPrefix("Bcc:") }, "no injected Bcc: header line")
        #expect(!s.contains("\r\nBcc: evil@x"), "the CRLF must be neutralized, not preserved")
        #expect(s.contains("a@b"))
    }

    @Test func crlf_in_from_override_does_not_inject_header() throws {
        var msg = ParsedMessage()
        msg.to = [ParsedAddress(displayName: nil, address: "a@b")]
        var opts = Options()
        opts.fromAddress = "x@y\r\nX-Evil: 1"
        let out = EmlBuilder.buildEml(raw: sampleRaw, finalRecipients: msg, options: opts)
        let s = String(data: out, encoding: .utf8) ?? ""
        let headerBlock = s.components(separatedBy: "\r\n\r\n").first ?? s
        let headerLines = headerBlock.components(separatedBy: "\r\n")
        #expect(!headerLines.contains { $0.hasPrefix("X-Evil:") }, "no injected X-Evil: header line")
    }

    @Test func round_trip_through_parser_preserves_html_body() throws {
        let html = "<html><body><table><tr><td>X</td></tr></table></body></html>"
        let bytes = Data("""
        Subject: round-trip
        From: me@host
        MIME-Version: 1.0
        Content-Type: text/html; charset=utf-8

        \(html)
        """.utf8)
        let r = try RFC822Parser.parse(bytes)
        var msg = ParsedMessage()
        msg.to = [ParsedAddress(displayName: nil, address: "you@host")]
        let out = EmlBuilder.buildEml(raw: r, finalRecipients: msg, options: Options())
        let s = String(data: out, encoding: .utf8) ?? ""
        #expect(s.contains("<table>"))
        #expect(s.contains("<td>X</td>"))
        #expect(s.contains("To: you@host"))
    }

    @Test func bcc_only_message_gets_no_to_header() throws {
        let bytes = Data("""
        Subject: bcc only
        From: me@host.test
        To: undisclosed-recipients:;
        Bcc: hidden@x.test
        Content-Type: text/plain; charset=utf-8

        body
        """.utf8)
        let raw = try RFC822Parser.parse(bytes)
        let msg = MIMEParser.parse(raw)
        #expect(msg.to.isEmpty, "empty group must not become a To recipient")
        #expect(msg.bcc.map(\.address) == ["hidden@x.test"])
        let out = EmlBuilder.buildEml(raw: raw, finalRecipients: msg, options: Options())
        let s = String(data: out, encoding: .utf8) ?? ""
        let headerLines = s.components(separatedBy: "\r\n\r\n")[0].components(separatedBy: "\r\n")
        let toLines = headerLines.filter { $0.lowercased().hasPrefix("to:") }
        #expect(toLines == [])
        #expect(headerLines.contains("Bcc: hidden@x.test"))

        let reparsedRaw = try RFC822Parser.parse(out)
        let reparsed = MIMEParser.parse(reparsedRaw)
        #expect(reparsed.to.isEmpty, "re-parse must give zero To recipients")
        #expect(reparsed.bcc.map(\.address) == ["hidden@x.test"])
    }

    @Test func to_header_omitted_when_there_are_no_recipients() throws {
        let out = EmlBuilder.buildEml(raw: sampleRaw, finalRecipients: ParsedMessage(), options: Options())
        let s = String(data: out, encoding: .utf8) ?? ""
        #expect(!s.contains("To:"), "no To header without any recipient")
    }

    @Test func cc_only_message_gets_no_to_header() throws {
        var msg = ParsedMessage()
        msg.cc = [ParsedAddress(displayName: nil, address: "copied@x.test")]
        let out = EmlBuilder.buildEml(raw: sampleRaw, finalRecipients: msg, options: Options())
        let s = String(data: out, encoding: .utf8) ?? ""
        let headerLines = s.components(separatedBy: "\r\n\r\n")[0].components(separatedBy: "\r\n")
        #expect(!headerLines.contains { $0.lowercased().hasPrefix("to:") }, "empty To must be omitted even with Cc present")
        #expect(headerLines.contains("Cc: copied@x.test"))
    }
}
