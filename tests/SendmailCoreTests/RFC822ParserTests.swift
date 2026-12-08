import Foundation
import SendmailCore
import Testing

@Suite struct RFC822ParserTests {
    @Test func simple_headers_and_body() throws {
        let input = "Subject: Hello\nFrom: a@x.com\n\nBody line.\n"
        let raw = try RFC822Parser.parse(Data(input.utf8))
        #expect(raw.value(for: "subject") == "Hello")
        #expect(raw.value(for: "From") == "a@x.com")
        #expect(String(decoding: raw.body, as: UTF8.self) == "Body line.\n")
    }

    @Test func case_insensitive_lookup() throws {
        let input = "SUBJECT: Hi\n\nBody.\n"
        let raw = try RFC822Parser.parse(Data(input.utf8))
        #expect(raw.value(for: "subject") == "Hi")
        #expect(raw.value(for: "Subject") == "Hi")
    }

    @Test func crlf_separator() throws {
        let input = "Subject: A\r\nFrom: b@x\r\n\r\nbody\r\n"
        let raw = try RFC822Parser.parse(Data(input.utf8))
        #expect(raw.value(for: "subject") == "A")
        #expect(String(decoding: raw.body, as: UTF8.self) == "body\r\n")
    }

    @Test func folded_header() throws {
        let input = "Subject: line one\n continuation line\n\nbody\n"
        let raw = try RFC822Parser.parse(Data(input.utf8))
        #expect(raw.value(for: "subject") == "line one continuation line")
    }

    @Test func unfolding_keeps_folding_whitespace() throws {
        let input = "Subject: line one\r\n\tafter a tab\r\nX-Spaced: a\r\n   b\r\n\r\nbody\r\n"
        let raw = try RFC822Parser.parse(Data(input.utf8))
        #expect(raw.value(for: "subject") == "line one\tafter a tab")
        #expect(raw.value(for: "x-spaced") == "a   b")
    }

    @Test func multiple_To_headers_collected() throws {
        let input = "To: a@x\nTo: b@x\n\nbody\n"
        let raw = try RFC822Parser.parse(Data(input.utf8))
        #expect(raw.values(for: "to") == ["a@x", "b@x"])
    }

    @Test func structured_parse_extracts_params() throws {
        let (main, params) = RFC822Parser.parseStructured("multipart/mixed; boundary=\"abc\"; charset=utf-8")
        #expect(main == "multipart/mixed")
        #expect(params["boundary"] == "abc")
        #expect(params["charset"] == "utf-8")
    }

    @Test func structured_parse_handles_quoted_semicolons() throws {
        let (main, params) = RFC822Parser.parseStructured("text/plain; name=\"weird;name.txt\"")
        #expect(main == "text/plain")
        #expect(params["name"] == "weird;name.txt")
    }

    @Test func leading_blank_line_means_no_headers() throws {
        for input in ["\nfirst paragraph\n\nsecond\n", "\r\nfirst paragraph\r\n\r\nsecond\r\n"] {
            let raw = try RFC822Parser.parse(Data(input.utf8))
            #expect(raw.headers.isEmpty, "headers parsed from \(input.debugDescription)")
            #expect(String(decoding: raw.body, as: UTF8.self) == String(input.dropFirst()))
        }
    }

    @Test func no_blank_line_treats_as_headers_only() throws {
        let input = "Subject: only-headers\n"
        let raw = try RFC822Parser.parse(Data(input.utf8))
        #expect(raw.value(for: "subject") == "only-headers")
        #expect(raw.body == Data())
    }
}
