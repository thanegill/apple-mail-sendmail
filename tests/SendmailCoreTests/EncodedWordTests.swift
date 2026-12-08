import Foundation
import SendmailCore
import Testing

@Suite struct EncodedWordTests {
    @Test func passthrough_when_no_encoded_word() throws {
        #expect(EncodedWord.decode("plain text") == "plain text")
    }

    @Test func base64_utf8() throws {
        #expect(EncodedWord.decode("=?UTF-8?B?aGVsbG8gd29ybGQ=?=") == "hello world")
    }

    @Test func base64_utf8_emoji() throws {
        #expect(EncodedWord.decode("=?UTF-8?B?aGVsbG8g8J+Riw==?=") == "hello 👋")
    }

    @Test func q_encoding_underscore_is_space() throws {
        #expect(EncodedWord.decode("=?UTF-8?Q?Hello_World?=") == "Hello World")
    }

    @Test func q_encoding_hex_byte_utf8() throws {
        #expect(EncodedWord.decode("=?UTF-8?Q?caf=C3=A9?=") == "café")
    }

    @Test func q_encoding_lowercase_hex_byte() throws {
        #expect(EncodedWord.decode("=?UTF-8?Q?caf=c3=a9?=") == "café")
    }

    @Test func iso_8859_1_q_encoding() throws {
        #expect(EncodedWord.decode("=?ISO-8859-1?Q?caf=E9?=") == "café")
    }

    @Test func adjacent_encoded_words_whitespace_dropped() throws {
        #expect(EncodedWord.decode("=?UTF-8?B?SGVsbG8=?= =?UTF-8?B?d29ybGQ=?=") == "Helloworld")
    }

    @Test func mixed_plain_and_encoded() throws {
        #expect(EncodedWord.decode("prefix =?UTF-8?B?bWlkZGxl?= suffix") == "prefix middle suffix")
    }

    @Test func windows_1252_curly_quotes() throws {
        // 0x93 -> U+201C (left double quote), 0x94 -> U+201D (right double quote).
        #expect(EncodedWord.decode("=?windows-1252?Q?=93hi=94?=") == "\u{201C}hi\u{201D}")
    }

    @Test func windows_1252_euro_sign() throws {
        // 0x80 -> U+20AC (euro sign) in cp1252.
        #expect(EncodedWord.decode("=?cp1252?Q?=80?=") == "\u{20AC}")
    }

    @Test func rfc2047_sec8_header_examples() throws {
        #expect(EncodedWord.decode("=?US-ASCII?Q?Keith_Moore?=") == "Keith Moore")
        #expect(EncodedWord.decode("=?ISO-8859-1?Q?Keld_J=F8rn_Simonsen?=") == "Keld J\u{F8}rn Simonsen")
        #expect(EncodedWord.decode("=?ISO-8859-1?Q?Andr=E9?= Pirard") == "Andr\u{E9} Pirard")
        #expect(EncodedWord.decode("=?ISO-8859-1?B?SWYgeW91IGNhbiByZWFkIHRoaXMgeW8=?= =?ISO-8859-2?B?dSB1bmRlcnN0YW5kIHRoZSBleGFtcGxlLg==?=") == "If you can read this you understand the example.")
        #expect(EncodedWord.decode("=?ISO-8859-1?Q?Olle_J=E4rnefors?=") == "Olle J\u{E4}rnefors")
        #expect(EncodedWord.decode("=?ISO-8859-1?Q?Patrik_F=E4ltstr=F6m?=") == "Patrik F\u{E4}ltstr\u{F6}m")
        // ISO-8859-8 Hebrew, in the logical order the octets carry.
        #expect(EncodedWord.decode("=?iso-8859-8?b?7eXs+SDv4SDp7Oj08A==?=") == "\u{05DD}\u{05D5}\u{05DC}\u{05E9} \u{05DF}\u{05D1} \u{05D9}\u{05DC}\u{05D8}\u{05E4}\u{05E0}")
    }

    @Test func rfc2047_sec8_display_table() throws {
        let table: [(String, String)] = [
            ("(=?ISO-8859-1?Q?a?=)", "(a)"),
            ("(=?ISO-8859-1?Q?a?= b)", "(a b)"),
            ("(=?ISO-8859-1?Q?a?= =?ISO-8859-1?Q?b?=)", "(ab)"),
            ("(=?ISO-8859-1?Q?a?=  =?ISO-8859-1?Q?b?=)", "(ab)"),
            ("(=?ISO-8859-1?Q?a?=\r\n    =?ISO-8859-1?Q?b?=)", "(ab)"),
            ("(=?ISO-8859-1?Q?a_b?=)", "(a b)"),
            ("(=?ISO-8859-1?Q?a?= =?ISO-8859-2?Q?_b?=)", "(a b)"),
        ]
        for (encoded, displayed) in table {
            let unfolded = encoded.replacingOccurrences(of: "\r\n", with: "")
            #expect(EncodedWord.decode(unfolded) == displayed, "\(encoded) decoded to \(EncodedWord.decode(unfolded)), want \(displayed)")
        }
    }

    @Test func rfc2231_sec5_charset_language_suffix() throws {
        #expect(EncodedWord.decode("=?US-ASCII*EN?Q?Keith_Moore?=") == "Keith Moore")
        #expect(EncodedWord.decode("=?ISO-8859-1*fr?Q?caf=E9?=") == "caf\u{E9}")
    }

    @Test func utf8_invalid_byte_falls_back_lossy() throws {
        // 0xA9 is a stray high byte, invalid as standalone UTF-8.
        let decoded = EncodedWord.decode("=?UTF-8?Q?caf=A9?=")
        #expect(!decoded.isEmpty, "invalid-byte utf-8 decode should not be empty")
        #expect(decoded.hasPrefix("caf"), "surrounding ascii text should survive")
    }
}
