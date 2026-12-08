import Foundation
import SendmailCore
import Testing

private let plainRaw: RawMessage = {
    let bytes = Data("""
    Subject: hi
    From: orig@origin.example.test
    MIME-Version: 1.0
    Content-Type: text/plain; charset=utf-8

    body
    """.utf8)
    return try! RFC822Parser.parse(bytes)
}()

private func headerValue(_ name: String, inEml eml: Data) throws -> String {
    let reparsed = try RFC822Parser.parse(eml)
    return try #require(reparsed.headers.first(where: { $0.0.lowercased() == name.lowercased() })?.1, "no \(name) header in .eml")
}

private func emlWithTo(_ recipients: [ParsedAddress], options: Options = Options()) -> Data {
    var msg = ParsedMessage()
    msg.to = recipients
    return EmlBuilder.buildEml(raw: plainRaw, finalRecipients: msg, options: options)
}

private func plainSender(fromName: String, fromAddress: String) throws -> String? {
    var opts = Options()
    opts.fromName = fromName
    opts.fromAddress = fromAddress
    var msg = ParsedMessage()
    msg.to = [ParsedAddress(displayName: nil, address: "u@example.test")]
    msg.body = "hi"
    return try plainSender(msg, options: opts)
}

private func roundTripToHeader(_ rawToValue: String) throws -> (parsed: ParsedAddress, emlTo: String, reparsed: [ParsedAddress]) {
    let source = try RFC822Parser.parse(Data("Subject: hi\nTo: \(rawToValue)\nContent-Type: text/plain\n\nbody\n".utf8))
    let parsed = MIMEParser.parse(source)
    try #require(parsed.to.count == 1)
    let eml = EmlBuilder.buildEml(raw: source, finalRecipients: parsed, options: Options())
    let emlTo = try headerValue("To", inEml: eml)
    return (parsed.to[0], emlTo, AddressParser.parse(emlTo))
}

private func expectEncodedWordsSplitBetweenScalars(_ input: String) throws {
    let encoded = EncodedWord.encode(input)
    let encodedWords = encoded.split(separator: " ")
    #expect(encodedWords.count > 1, "expected several encoded-words, got \(encoded)")
    for word in encodedWords {
        #expect(word.count <= 75, "encoded-word over 75 chars: \(word)")
        let payload = word.dropFirst("=?UTF-8?B?".count).dropLast("?=".count)
        let bytes = Data(base64Encoded: String(payload)) ?? Data()
        #expect(String(data: bytes, encoding: .utf8) != nil, "encoded-word \(word) splits a character")
    }
    let decoded = EncodedWord.decode(encoded)
    #expect(Array(decoded.unicodeScalars) == Array(input.unicodeScalars), "round trip changed \(input) into \(decoded)")
}

@Suite struct MailboxFormatTests {
    @Test func display_name_with_space_run_is_quoted_and_round_trips() throws {
        let spaced = try roundTripToHeader(#""Quoted   Spaces" <q@x.test>"#)
        #expect(spaced.emlTo == #""Quoted   Spaces" <q@x.test>"#)
        #expect(spaced.reparsed.map(\.displayName) == ["Quoted   Spaces"])
        let plain = try roundTripToHeader("Plain Name <p@x.test>")
        #expect(plain.emlTo == "Plain Name <p@x.test>")
    }

    @Test func quoted_pair_display_name_round_trips_without_double_escaping() throws {
        let bob = try roundTripToHeader(#""Smith \"Bob\"" <a@x.test>"#)
        #expect(bob.parsed.displayName == #"Smith "Bob""#)
        #expect(bob.emlTo == #""Smith \"Bob\"" <a@x.test>"#)
        try #require(bob.reparsed.count == 1)
        #expect(bob.reparsed[0].displayName == bob.parsed.displayName)

        let backslash = try roundTripToHeader(#""a\\b" <b@x.test>"#)
        #expect(backslash.parsed.displayName == #"a\b"#)
        #expect(backslash.emlTo == #""a\\b" <b@x.test>"#)
        try #require(backslash.reparsed.count == 1)
        #expect(backslash.reparsed[0].displayName == backslash.parsed.displayName)
    }

    @Test func escaped_quote_does_not_end_quoted_string_for_comment_stripping() throws {
        let result = try roundTripToHeader(#""Smith \"Bob (x)\"" <a@x.test>"#)
        #expect(result.parsed.displayName == #"Smith "Bob (x)""#)
        try #require(result.reparsed.count == 1)
        #expect(result.reparsed[0].displayName == result.parsed.displayName)
    }

    @Test func partly_quoted_display_name_round_trips() throws {
        let result = try roundTripToHeader(#""Doe, John" Jr <a@x.test>"#)
        #expect(result.parsed.displayName == "Doe, John Jr")
        #expect(result.emlTo == #""Doe, John Jr" <a@x.test>"#)
        try #require(result.reparsed.count == 1)
        #expect(result.reparsed[0].displayName == result.parsed.displayName)
        #expect(result.reparsed[0].address == "a@x.test")
    }

    @Test func encoder_splits_between_two_byte_scalars() throws {
        // "ab" puts byte 45 in the middle of the 22nd e-acute.
        try expectEncodedWordsSplitBetweenScalars("ab" + String(repeating: "é", count: 30))
    }

    @Test func encoder_splits_around_four_byte_emoji() throws {
        // The emoji occupies bytes 43-46, straddling the 45-byte boundary.
        try expectEncodedWordsSplitBetweenScalars(String(repeating: "x", count: 42) + "😀" + " tail")
    }

    @Test func to_with_comma_display_name_round_trips_through_eml() throws {
        let source = try RFC822Parser.parse(Data("""
        Subject: hi
        To: "Doe, John" <j@x.test>, b@y.test
        Content-Type: text/plain

        body
        """.utf8))
        let parsed = MIMEParser.parse(source)
        try #require(parsed.to.count == 2)

        let eml = EmlBuilder.buildEml(raw: source, finalRecipients: parsed, options: Options())
        let reparsed = AddressParser.parse(try headerValue("To", inEml: eml))
        try #require(reparsed.count == 2)
        #expect(reparsed[0].displayName == "Doe, John")
        #expect(reparsed[0].address == "j@x.test")
        #expect(reparsed[1].displayName == nil)
        #expect(reparsed[1].address == "b@y.test")
    }

    @Test func from_with_comma_in_F_is_quoted_in_eml() throws {
        var opts = Options()
        opts.fromName = "Doe, John"
        opts.fromAddress = "j@x.test"
        let eml = emlWithTo([ParsedAddress(displayName: nil, address: "u@example.test")], options: opts)
        let from = try headerValue("From", inEml: eml)
        #expect(from == "\"Doe, John\" <j@x.test>")
        let reparsed = AddressParser.parse(from)
        try #require(reparsed.count == 1)
        #expect(reparsed[0].displayName == "Doe, John")
        #expect(reparsed[0].address == "j@x.test")
    }

    @Test func plain_sender_quotes_comma_display_name() throws {
        try #expect(plainSender(fromName: "Doe, John", fromAddress: "j@x.test") == #""Doe, John" <j@x.test>"#)
    }

    @Test func each_special_forces_quoting() throws {
        for special in ["(", ")", "<", ">", "[", "]", ":", ";", "@", ",", "."] {
            let name = "A\(special)B"
            let to = try headerValue("To", inEml: emlWithTo([ParsedAddress(displayName: name, address: "a@x.test")]))
            #expect(to == "\"\(name)\" <a@x.test>")
        }
    }

    @Test func quoted_string_escapes_backslash_and_dquote() throws {
        let name = #"Say "hi" \ bye"#
        let to = try headerValue("To", inEml: emlWithTo([ParsedAddress(displayName: name, address: "q@x.test")]))
        #expect(to == #""Say \"hi\" \\ bye" <q@x.test>"#)
    }

    @Test func atext_display_name_stays_unquoted() throws {
        let name = "Build-Bot #1 O'Neil"
        let to = try headerValue("To", inEml: emlWithTo([ParsedAddress(displayName: name, address: "b@x.test")]))
        #expect(to == "\(name) <b@x.test>")
    }

    @Test func non_ascii_display_name_is_rfc2047_encoded_in_eml() throws {
        let name = "Zoë Ünïcode, Ltd"
        let to = try headerValue("To", inEml: emlWithTo([ParsedAddress(displayName: name, address: "z@x.test")]))
        #expect(to.unicodeScalars.allSatisfy { $0.isASCII }, "To header must be pure ASCII, got \(to)")
        #expect(to.hasPrefix("=?UTF-8?B?"), "expected an encoded-word, got \(to)")
        let reparsed = AddressParser.parse(to)
        try #require(reparsed.count == 1)
        #expect(reparsed[0].displayName == name)
        #expect(reparsed[0].address == "z@x.test")
    }

    @Test func long_non_ascii_display_name_splits_into_short_encoded_words() throws {
        let name = String(repeating: "Ünïcödé ", count: 12) + "end"
        let to = try headerValue("To", inEml: emlWithTo([ParsedAddress(displayName: name, address: "l@x.test")]))
        let encodedWords = to.split(separator: " ").filter { $0.hasPrefix("=?") }
        #expect(encodedWords.count > 1, "expected several encoded-words, got \(to)")
        #expect(encodedWords.allSatisfy { $0.count <= 75 }, "encoded-word over 75 chars in \(to)")
        let reparsed = AddressParser.parse(to)
        try #require(reparsed.count == 1)
        #expect(reparsed[0].displayName == name)
    }

    @Test func plain_sender_keeps_non_ascii_literal() throws {
        try #expect(plainSender(fromName: "Zoë", fromAddress: "z@x.test") == "Zoë <z@x.test>")
        let withComma = try plainSender(fromName: "Zoë, Ann", fromAddress: "z@x.test")
        #expect(withComma == #""Zoë, Ann" <z@x.test>"#)
        #expect(withComma?.contains("=?UTF-8?") == false, "the sender must not be RFC 2047 encoded")
    }
}
