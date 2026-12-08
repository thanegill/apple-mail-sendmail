import Foundation
import SendmailCore
import Testing

private func attachmentFilenames(contentDisposition: String) throws -> [String] {
    let input = """
    Subject: 2231
    MIME-Version: 1.0
    Content-Type: multipart/mixed; boundary="BOUND"

    --BOUND
    Content-Type: text/plain; charset=utf-8

    Body.
    --BOUND
    Content-Type: application/pdf
    Content-Disposition: \(contentDisposition)

    x
    --BOUND--
    """
    return MIMEParser.parse(try RFC822Parser.parse(Data(input.utf8))).attachments.map(\.filename)
}

@Suite struct MIMEParserTests {
    @Test func simple_text_plain() throws {
        let input = "Subject: Hi\nContent-Type: text/plain; charset=utf-8\n\nHello.\n"
        let raw = try RFC822Parser.parse(Data(input.utf8))
        let msg = MIMEParser.parse(raw)
        #expect(msg.subject == "Hi")
        #expect(msg.body == "Hello.\n")
        #expect(msg.attachments.isEmpty)
    }

    @Test func quoted_printable_body() throws {
        let input = """
        Subject: QP
        Content-Type: text/plain; charset=utf-8
        Content-Transfer-Encoding: quoted-printable

        caf=C3=A9 is good
        """
        let raw = try RFC822Parser.parse(Data(input.utf8))
        let msg = MIMEParser.parse(raw)
        #expect(msg.body == "café is good")
    }

    @Test func quoted_printable_lowercase_hex() throws {
        let input = """
        Subject: QP
        Content-Type: text/plain; charset=utf-8
        Content-Transfer-Encoding: quoted-printable

        caf=c3=a9 is good
        """
        let raw = try RFC822Parser.parse(Data(input.utf8))
        let msg = MIMEParser.parse(raw)
        #expect(msg.body == "café is good")
    }

    @Test func quoted_printable_invalid_hex_kept_literal() throws {
        let input = """
        Subject: QP
        Content-Type: text/plain; charset=utf-8
        Content-Transfer-Encoding: quoted-printable

        a=ZZb
        """
        let raw = try RFC822Parser.parse(Data(input.utf8))
        let msg = MIMEParser.parse(raw)
        #expect(msg.body == "a=ZZb")
    }

    @Test func rfc2045_quoted_printable_transport_padding() throws {
        for lineBreak in ["\n", "\r\n"] {
            let body = ["padded   ", "soft= \t", "break", "kept=20", "tab=09", "end="].joined(separator: lineBreak)
            let input = "Content-Type: text/plain; charset=utf-8\(lineBreak)Content-Transfer-Encoding: quoted-printable\(lineBreak)\(lineBreak)\(body)"
            let msg = MIMEParser.parse(try RFC822Parser.parse(Data(input.utf8)))
            #expect(msg.body == ["padded", "softbreak", "kept ", "tab\t", "end"].joined(separator: lineBreak))
        }
    }

    @Test func base64_body() throws {
        let input = """
        Subject: B64
        Content-Type: text/plain; charset=utf-8
        Content-Transfer-Encoding: base64

        SGVsbG8K
        """
        let raw = try RFC822Parser.parse(Data(input.utf8))
        let msg = MIMEParser.parse(raw)
        #expect(msg.body == "Hello\n")
    }

    @Test func multipart_with_attachment() throws {
        let input = """
        To: a@x.com
        Subject: with attachment
        MIME-Version: 1.0
        Content-Type: multipart/mixed; boundary="BOUND"

        --BOUND
        Content-Type: text/plain; charset=utf-8

        Body part text.
        --BOUND
        Content-Type: application/octet-stream; name="data.bin"
        Content-Disposition: attachment; filename="data.bin"
        Content-Transfer-Encoding: base64

        SGVsbG8K
        --BOUND--
        """
        let raw = try RFC822Parser.parse(Data(input.utf8))
        let msg = MIMEParser.parse(raw)
        #expect(msg.body == "Body part text.")
        try #require(msg.attachments.count == 1)
        #expect(msg.attachments[0].filename == "data.bin")
        #expect(msg.attachments[0].contentType == "application/octet-stream")
        #expect(msg.attachments[0].data == Data("Hello\n".utf8))
    }

    @Test func subject_encoded_word_decoded() throws {
        let input = "Subject: =?UTF-8?B?SGVsbG8=?=\nContent-Type: text/plain\n\nbody"
        let raw = try RFC822Parser.parse(Data(input.utf8))
        let msg = MIMEParser.parse(raw)
        #expect(msg.subject == "Hello")
    }

    @Test func to_cc_bcc_collected() throws {
        let input = """
        To: a@x, "Bob B" <b@y>
        Cc: c@z
        Bcc: d@w
        Subject: recipients
        Content-Type: text/plain

        body
        """
        let raw = try RFC822Parser.parse(Data(input.utf8))
        let msg = MIMEParser.parse(raw)
        try #require(msg.to.count == 2)
        #expect(msg.to[0].address == "a@x")
        #expect(msg.to[1].displayName == "Bob B")
        #expect(msg.to[1].address == "b@y")
        #expect(msg.cc.first?.address == "c@z")
        #expect(msg.bcc.first?.address == "d@w")
    }

    @Test func from_header_first_mailbox_collected() throws {
        let input = """
        From: "Work Bot" <work@example.test>, other@example.test
        To: a@example.test
        Content-Type: text/plain

        body
        """
        let raw = try RFC822Parser.parse(Data(input.utf8))
        let msg = MIMEParser.parse(raw)
        #expect(msg.from?.displayName == "Work Bot")
        #expect(msg.from?.address == "work@example.test")
    }

    @Test func from_header_encoded_word_display_name_decoded() throws {
        let input = "From: =?UTF-8?B?QsO8cm8gQm90?= <work@example.test>\nContent-Type: text/plain\n\nbody"
        let raw = try RFC822Parser.parse(Data(input.utf8))
        let msg = MIMEParser.parse(raw)
        #expect(msg.from?.displayName == "Büro Bot")
        #expect(msg.from?.address == "work@example.test")
    }

    @Test func missing_from_header_leaves_from_nil() throws {
        let input = "To: a@example.test\nContent-Type: text/plain\n\nbody"
        let raw = try RFC822Parser.parse(Data(input.utf8))
        let msg = MIMEParser.parse(raw)
        #expect(msg.from == nil)
    }

    @Test func html_only_body_stripped_to_text() throws {
        let input = """
        Subject: html
        Content-Type: text/html; charset=utf-8

        <html><body><p>Hi&nbsp;there</p></body></html>
        """
        let raw = try RFC822Parser.parse(Data(input.utf8))
        let msg = MIMEParser.parse(raw)
        #expect(msg.body.contains("Hi"))
        #expect(msg.body.contains("there"))
        #expect(!msg.body.contains("<p>"))
    }

    @Test func html_body_preserved_alongside_plain_text() throws {
        // The text/html part must not become a phantom attachment once
        // text/plain has filled the body.
        let input = """
        Subject: dual
        Content-Type: multipart/alternative; boundary="ALT"

        --ALT
        Content-Type: text/plain; charset=utf-8

        plain body
        --ALT
        Content-Type: text/html; charset=utf-8

        <html><body><p>html body</p></body></html>
        --ALT--
        """
        let raw = try RFC822Parser.parse(Data(input.utf8))
        let msg = MIMEParser.parse(raw)
        #expect(msg.body == "plain body")
        try #require(msg.htmlBody != nil)
        #expect(msg.htmlBody!.contains("<p>html body</p>"))
        #expect(msg.attachments.isEmpty, "text/html sibling must not be promoted to an attachment")
    }

    @Test func multipart_mixed_wrapper_with_no_attachments() throws {
        // email-output's shape without --attach: a multipart/mixed wrapper
        // around only the multipart/alternative body.
        let input = """
        Subject: wrapped
        MIME-Version: 1.0
        Content-Type: multipart/mixed; boundary="OUTER"

        --OUTER
        Content-Type: multipart/alternative; boundary="INNER"

        --INNER
        Content-Type: text/plain; charset=utf-8



        --INNER
        Content-Type: text/html; charset=utf-8

        <html><head><style>p { color: red; }</style></head><body><p>hello</p></body></html>
        --INNER--
        --OUTER--
        """
        let raw = try RFC822Parser.parse(Data(input.utf8))
        let msg = MIMEParser.parse(raw)
        #expect(msg.attachments.isEmpty, "outer multipart/mixed wrapper must not count as an attachment")
        try #require(msg.htmlBody != nil)
        #expect(msg.htmlBody!.contains("<p>hello</p>"))
        #expect(msg.body.contains("hello"))
        #expect(!msg.body.contains("color: red"), "CSS leaked into body: \(msg.body)")
    }

    @Test func html_only_message_populates_both_body_and_htmlBody() throws {
        let input = "Subject: html\nContent-Type: text/html; charset=utf-8\n\n<p>only</p>"
        let raw = try RFC822Parser.parse(Data(input.utf8))
        let msg = MIMEParser.parse(raw)
        #expect(msg.body == "only")
        #expect(msg.htmlBody == "<p>only</p>")
    }

    @Test func plain_only_message_leaves_htmlBody_nil() throws {
        let input = "Subject: plain\nContent-Type: text/plain\n\njust text"
        let raw = try RFC822Parser.parse(Data(input.utf8))
        let msg = MIMEParser.parse(raw)
        #expect(msg.body == "just text")
        #expect(msg.htmlBody == nil)
    }

    @Test func html_style_block_contents_dropped() throws {
        let input = """
        Subject: styled
        Content-Type: text/html; charset=utf-8

        <html>
        <head>
        <style>
        pre { padding: 0.3em; background: #F0F0F0; }
        table td { border-color: #dbdbdb; }
        </style>
        </head>
        <body>
        <p>test1</p>
        </body>
        </html>
        """
        let raw = try RFC822Parser.parse(Data(input.utf8))
        let msg = MIMEParser.parse(raw)
        #expect(!msg.body.contains("padding"), "CSS leaked into body: \(msg.body)")
        #expect(!msg.body.contains("border-color"), "CSS leaked into body: \(msg.body)")
        #expect(msg.body.contains("test1"))
    }

    @Test func multipart_alternative_empty_plain_falls_back_to_html() throws {
        let input = """
        Subject: empty plain fallback
        Content-Type: multipart/alternative; boundary="ALT"

        --ALT
        Content-Type: text/plain; charset=utf-8



        --ALT
        Content-Type: text/html; charset=utf-8

        <html><head><style>p { color: red; }</style></head><body><p>fallback text</p></body></html>
        --ALT--
        """
        let raw = try RFC822Parser.parse(Data(input.utf8))
        let msg = MIMEParser.parse(raw)
        #expect(msg.body.contains("fallback text"))
        #expect(!msg.body.contains("color: red"))
    }

    @Test func html_paragraphs_become_newline_separated() throws {
        let html = "<html><body><p>one</p><p>two</p><p>three</p></body></html>"
        let input = "Subject: paras\nContent-Type: text/html\n\n\(html)"
        let raw = try RFC822Parser.parse(Data(input.utf8))
        let msg = MIMEParser.parse(raw)
        #expect(msg.body == "one\ntwo\nthree")
    }

    @Test func inline_related_image_not_promoted_to_attachment() throws {
        // A named attachment beside the inline image still counts.
        let input = """
        Subject: related
        MIME-Version: 1.0
        Content-Type: multipart/related; boundary="REL"

        --REL
        Content-Type: text/html; charset=utf-8

        <html><body><p>see <img src="cid:img1"></p></body></html>
        --REL
        Content-Type: image/png
        Content-Disposition: inline
        Content-ID: <img1>
        Content-Transfer-Encoding: base64

        SGVsbG8K
        --REL
        Content-Type: application/pdf; name="x.pdf"
        Content-Disposition: attachment; filename="x.pdf"
        Content-Transfer-Encoding: base64

        SGVsbG8K
        --REL--
        """
        let raw = try RFC822Parser.parse(Data(input.utf8))
        let msg = MIMEParser.parse(raw)
        #expect(msg.attachments.count == 1, "inline image must not be promoted to an attachment")
        #expect(msg.attachments[0].filename == "x.pdf")
        #expect(msg.attachments[0].contentType == "application/pdf")
        try #require(msg.htmlBody != nil)
    }

    @Test func attachment_filename_preserves_case() throws {
        let input = """
        Subject: case
        MIME-Version: 1.0
        Content-Type: multipart/mixed; boundary="BOUND"

        --BOUND
        Content-Type: text/plain; charset=utf-8

        Body.
        --BOUND
        Content-Type: application/pdf
        Content-Disposition: attachment; filename="Report-Q3.PDF"
        Content-Transfer-Encoding: base64

        SGVsbG8K
        --BOUND--
        """
        let msg = MIMEParser.parse(try RFC822Parser.parse(Data(input.utf8)))
        try #require(msg.attachments.count == 1)
        #expect(msg.attachments[0].filename == "Report-Q3.PDF")
    }

    @Test func attachment_filename_encoded_word_decoded() throws {
        // The base64 payload of the encoded-word is case-sensitive; "w6l0w6kucGRm"
        // is the UTF-8 bytes of "\u{E9}t\u{E9}.pdf".
        let input = """
        Subject: ew
        MIME-Version: 1.0
        Content-Type: multipart/mixed; boundary="BOUND"

        --BOUND
        Content-Type: text/plain; charset=utf-8

        Body.
        --BOUND
        Content-Type: application/pdf
        Content-Disposition: attachment; filename="=?UTF-8?B?w6l0w6kucGRm?="
        Content-Transfer-Encoding: base64

        SGVsbG8K
        --BOUND--
        """
        let msg = MIMEParser.parse(try RFC822Parser.parse(Data(input.utf8)))
        try #require(msg.attachments.count == 1)
        #expect(msg.attachments[0].filename == "\u{E9}t\u{E9}.pdf")
    }

    @Test func uppercase_disposition_type_and_param_name() throws {
        let input = """
        Subject: upper
        MIME-Version: 1.0
        Content-Type: multipart/mixed; boundary="BOUND"

        --BOUND
        Content-Type: text/plain; charset=utf-8

        Body.
        --BOUND
        Content-Type: text/plain; charset=utf-8
        Content-Disposition: ATTACHMENT

        attached text
        --BOUND
        Content-Type: text/csv
        Content-Disposition: ATTACHMENT; Filename="Notes.CSV"

        a,b
        --BOUND
        Content-Type: image/png
        Content-Disposition: INLINE
        Content-Transfer-Encoding: base64

        SGVsbG8K
        --BOUND--
        """
        let msg = MIMEParser.parse(try RFC822Parser.parse(Data(input.utf8)))
        #expect(msg.body == "Body.")
        #expect(msg.attachments.map(\.filename) == ["attachment-1.bin", "Notes.CSV"])
    }

    @Test func rfc2231_extended_filename_preferred_over_plain() throws {
        let input = """
        Subject: 2231
        MIME-Version: 1.0
        Content-Type: multipart/mixed; boundary="BOUND"

        --BOUND
        Content-Type: text/plain; charset=utf-8

        Body.
        --BOUND
        Content-Type: application/pdf
        Content-Disposition: attachment; filename="ete.pdf"; filename*=UTF-8''%C3%A9t%C3%A9.pdf

        x
        --BOUND--
        """
        let msg = MIMEParser.parse(try RFC822Parser.parse(Data(input.utf8)))
        #expect(msg.attachments.map(\.filename) == ["\u{E9}t\u{E9}.pdf"])
    }

    @Test func rfc2231_content_type_name_with_charset_and_language() throws {
        let input = """
        Subject: 2231
        MIME-Version: 1.0
        Content-Type: multipart/mixed; boundary="BOUND"

        --BOUND
        Content-Type: text/plain; charset=utf-8

        Body.
        --BOUND
        Content-Type: text/plain; name*=iso-8859-1'fr'R%E9sum%E9.txt

        x
        --BOUND--
        """
        let msg = MIMEParser.parse(try RFC822Parser.parse(Data(input.utf8)))
        #expect(msg.body == "Body.")
        #expect(msg.attachments.map(\.filename) == ["R\u{E9}sum\u{E9}.txt"])
    }

    @Test func rfc2231_filename_continuations() throws {
        let input = """
        Subject: 2231
        MIME-Version: 1.0
        Content-Type: multipart/mixed; boundary="BOUND"

        --BOUND
        Content-Type: text/plain; charset=utf-8

        Body.
        --BOUND
        Content-Type: application/pdf
        Content-Disposition: attachment; filename*1*=%C3%A9-Long; filename*0*=UTF-8''%C3%A9t; filename*2=" Name.pdf"

        x
        --BOUND--
        """
        let msg = MIMEParser.parse(try RFC822Parser.parse(Data(input.utf8)))
        #expect(msg.attachments.map(\.filename) == ["\u{E9}t\u{E9}-Long Name.pdf"])
    }

    @Test func rfc2231_literal_continuations_rfc2047_decoded() throws {
        try #expect(attachmentFilenames(contentDisposition: #"attachment; filename*0="=?UTF-8?B?w6l0"; filename*1="w6kucGRm?=""#) == ["\u{E9}t\u{E9}.pdf"])
        try #expect(attachmentFilenames(contentDisposition: #"attachment; filename*0="=?UTF-8?B?w6l0w6kucGRm?=""#) == ["\u{E9}t\u{E9}.pdf"])
    }

    // The RFC's `title` and `URL` parameters are renamed to `filename`.
    @Test func rfc2231_section_examples() throws {
        try #expect(attachmentFilenames(contentDisposition: #"attachment; filename*0="ftp://"; filename*1="cs.utk.edu/pub/moore/bulk-mailer/bulk-mailer.tar""#) == ["ftp://cs.utk.edu/pub/moore/bulk-mailer/bulk-mailer.tar"])
        try #expect(attachmentFilenames(contentDisposition: "attachment; filename*=us-ascii'en-us'This%20is%20%2A%2A%2Afun%2A%2A%2A") == ["This is ***fun***"])
        try #expect(attachmentFilenames(contentDisposition: #"attachment; filename*0*=us-ascii'en'This%20is%20even%20more%20; filename*1*=%2A%2A%2Afun%2A%2A%2A%20; filename*2="isn't it!""#) == ["This is even more ***fun*** isn't it!"])
    }

    @Test func rfc2045_charset_followed_by_comment() throws {
        let input = "Content-Type: text/plain; charset=iso-8859-1 (Latin text)\nContent-Transfer-Encoding: quoted-printable\n\ncaf=E9"
        let msg = MIMEParser.parse(try RFC822Parser.parse(Data(input.utf8)))
        #expect(msg.body == "caf\u{E9}")
    }

    @Test func rfc2046_sec5_1_1_sample_with_headerless_part() throws {
        let input = """
        From: Nathaniel Borenstein <nsb@bellcore.com>
        To: Ned Freed <ned@innosoft.com>
        Date: Sun, 21 Mar 1993 23:56:48 -0800 (PST)
        Subject: Sample message
        MIME-Version: 1.0
        Content-type: multipart/mixed; boundary="simple boundary"

        This is the preamble.  It is to be ignored, though it
        is a handy place for composition agents to include an
        explanatory note to non-MIME conformant readers.

        --simple boundary

        This is implicitly typed plain US-ASCII text.
        It does NOT end with a linebreak.
        --simple boundary
        Content-type: text/plain; charset=us-ascii

        This is explicitly typed plain US-ASCII text.
        It DOES end with a linebreak.

        --simple boundary--

        This is the epilogue.  It is also to be ignored.
        """
        let msg = MIMEParser.parse(try RFC822Parser.parse(Data(input.utf8)))
        #expect(msg.body == "This is implicitly typed plain US-ASCII text.\nIt does NOT end with a linebreak.")
        #expect(msg.attachments.isEmpty)
    }

    @Test func only_the_line_break_before_a_delimiter_is_dropped() throws {
        for lineBreak in ["\n", "\r\n"] {
            let input = [
                "Content-Type: multipart/mixed; boundary=\"B\"",
                "",
                "--B",
                "Content-Type: text/plain; charset=utf-8",
                "",
                "Body.",
                "",
                "",
                "--B",
                "Content-Type: text/plain",
                "Content-Disposition: attachment; filename=\"notes.txt\"",
                "",
                "line one",
                "",
                "--B--",
                "",
            ].joined(separator: lineBreak)
            let msg = MIMEParser.parse(try RFC822Parser.parse(Data(input.utf8)))
            #expect(msg.body == "Body.\(lineBreak)\(lineBreak)")
            #expect(msg.attachments.map(\.data) == [Data("line one\(lineBreak)".utf8)])
        }
    }

    @Test func rfc2046_digest_parts_default_to_message_rfc822() throws {
        let input = """
        Subject: Internet Digest, volume 42
        MIME-Version: 1.0
        Content-Type: multipart/mixed; boundary="---- main boundary ----"

        ------ main boundary ----

        ...Introductory text or table of contents...

        ------ main boundary ----
        Content-Type: multipart/digest; boundary="---- next message ----"

        ------ next message ----

        From: someone-else
        Subject: my opinion

        ...body goes here ...

        ------ next message ----
        Content-Type: text/plain

        typed explicitly
        ------ next message ------

        ------ main boundary ------
        """
        let msg = MIMEParser.parse(try RFC822Parser.parse(Data(input.utf8)))
        #expect(msg.body == "...Introductory text or table of contents...\n")
        #expect(msg.attachments.map(\.contentType) == ["message/rfc822"])
        #expect(String(decoding: msg.attachments[0].data, as: UTF8.self).hasPrefix("From: someone-else\n"))
    }

    // As CPython's test_email msg_33 sends them.
    @Test func rfc2231_extended_boundary_and_charset() throws {
        let input = """
        Content-Type: multipart/signed; micalg*=ansi-x3.4-1968''pgp-md5;
        \tboundary*="ansi-x3.4-1968''EeQfGwPcQSOJBaQU"

        --EeQfGwPcQSOJBaQU
        Content-Type: text/plain; charset*=us-ascii''iso-8859-1
        Content-Transfer-Encoding: quoted-printable

        caf=E9
        --EeQfGwPcQSOJBaQU--
        """
        let msg = MIMEParser.parse(try RFC822Parser.parse(Data(input.utf8)))
        #expect(msg.body == "caf\u{E9}")
    }

    @Test func rfc2231_continuation_gap_stops_joining() throws {
        try #expect(attachmentFilenames(contentDisposition: "attachment; filename*0*=UTF-8''a; filename*2*=c") == ["a"])
    }

    @Test func rfc2231_malformed_percent_escapes_kept_literal() throws {
        try #expect(attachmentFilenames(contentDisposition: "attachment; filename*=UTF-8''a%ZZb%") == ["a%ZZb%"])
        try #expect(attachmentFilenames(contentDisposition: "attachment; filename*=UTF-8''a%4") == ["a%4"])
    }

    @Test func rfc2231_extended_preferred_over_continuations() throws {
        try #expect(attachmentFilenames(contentDisposition: "attachment; filename*0*=UTF-8''cont.pdf; filename*=UTF-8''whole.pdf") == ["whole.pdf"])
    }

    @Test func stripHTML_does_not_double_decode_escaped_entity() throws {
        let input = "Subject: e\nContent-Type: text/html; charset=utf-8\n\n<p>&amp;lt;</p>"
        let raw = try RFC822Parser.parse(Data(input.utf8))
        let msg = MIMEParser.parse(raw)
        #expect(msg.body == "&lt;")
    }

    @Test func stripHTML_decodes_numeric_and_hex_references() throws {
        let rsquo = "\u{2019}"
        let dec = "Subject: e\nContent-Type: text/html; charset=utf-8\n\n<p>it&#8217;s</p>"
        let msgDec = MIMEParser.parse(try RFC822Parser.parse(Data(dec.utf8)))
        #expect(msgDec.body == "it\(rsquo)s")

        let hex = "Subject: e\nContent-Type: text/html; charset=utf-8\n\n<p>it&#x2019;s</p>"
        let msgHex = MIMEParser.parse(try RFC822Parser.parse(Data(hex.utf8)))
        #expect(msgHex.body == "it\(rsquo)s")
    }

    @Test func stripHTML_basic_tag_and_entity_mix() throws {
        let input = """
        Subject: mix
        Content-Type: text/html; charset=utf-8

        <p>Tom &amp; Jerry say &lt;hi&gt; &quot;now&quot;</p>
        """
        let raw = try RFC822Parser.parse(Data(input.utf8))
        let msg = MIMEParser.parse(raw)
        #expect(msg.body == "Tom & Jerry say <hi> \"now\"")
    }

    @Test func multipart_alternative_picks_text_plain() throws {
        let input = """
        Subject: alt
        Content-Type: multipart/alternative; boundary="ALT"

        --ALT
        Content-Type: text/plain; charset=utf-8

        plain version
        --ALT
        Content-Type: text/html; charset=utf-8

        <p>html version</p>
        --ALT--
        """
        let raw = try RFC822Parser.parse(Data(input.utf8))
        let msg = MIMEParser.parse(raw)
        #expect(msg.body == "plain version")
    }
}
