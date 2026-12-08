import Foundation
import SendmailCore
import Testing

@Suite struct AddressParserTests {
    @Test func bare_address() throws {
        let r = AddressParser.parse("a@x.com")
        try #require(r.count == 1)
        #expect(r[0].address == "a@x.com")
        #expect(r[0].displayName == nil)
    }

    @Test func angle_addr_with_display_name() throws {
        let r = AddressParser.parse("Alice <a@x.com>")
        try #require(r.count == 1)
        #expect(r[0].displayName == "Alice")
        #expect(r[0].address == "a@x.com")
    }

    @Test func quoted_display_name() throws {
        let r = AddressParser.parse("\"Last, First\" <a@x.com>")
        try #require(r.count == 1)
        #expect(r[0].displayName == "Last, First")
        #expect(r[0].address == "a@x.com")
    }

    @Test func comma_inside_quotes_not_separator() throws {
        let r = AddressParser.parse("\"Last, First\" <a@x>, b@y")
        try #require(r.count == 2)
        #expect(r[0].displayName == "Last, First")
        #expect(r[1].address == "b@y")
    }

    @Test func parenthesized_comment_stripped() throws {
        let r = AddressParser.parse("a@x.com (Alice the Author)")
        try #require(r.count == 1)
        #expect(r[0].address == "a@x.com")
        #expect(r[0].displayName == nil)
    }

    @Test func multiple_addresses() throws {
        let r = AddressParser.parse("a@x, Bob <b@y>, c@z")
        try #require(r.count == 3)
        #expect(r[0].address == "a@x")
        #expect(r[1].displayName == "Bob")
        #expect(r[1].address == "b@y")
        #expect(r[2].address == "c@z")
    }

    @Test func encoded_word_display_name_decoded() throws {
        let r = AddressParser.parse("=?UTF-8?B?SmFuZQ==?= <jane@x>")
        try #require(r.count == 1)
        #expect(r[0].displayName == "Jane")
        #expect(r[0].address == "jane@x")
    }

    @Test func empty_input_returns_empty() throws {
        #expect(AddressParser.parse("").isEmpty)
        #expect(AddressParser.parse(",, ,").isEmpty)
    }

    @Test func malformed_empty_angle_pair_never_yields_empty_address() throws {
        let r = AddressParser.parse("<a@x> <>")
        try #require(r.count == 1)
        #expect(!r[0].address.isEmpty, "must never emit an empty address")
        #expect(r[0].address == "a@x")
        let n = AddressParser.parse("Bob <b@y>")
        try #require(n.count == 1)
        #expect(n[0].displayName == "Bob")
        #expect(n[0].address == "b@y")
    }

    @Test func empty_group_yields_no_addresses() throws {
        #expect(AddressParser.parse("undisclosed-recipients:;").isEmpty)
        #expect(AddressParser.parse("undisclosed-recipients: ;").isEmpty)
    }

    @Test func group_yields_member_mailboxes_without_group_name() throws {
        let r = AddressParser.parse("Team: a@x.test, b@y.test;")
        #expect(r.map(\.address) == ["a@x.test", "b@y.test"])
        #expect(r[0].displayName == nil)
        #expect(r[1].displayName == nil)
    }

    @Test func group_members_keep_display_names() throws {
        let r = AddressParser.parse("Team: \"Last, First\" <a@x.test>, Bob <b@y.test>;")
        #expect(r.map(\.address) == ["a@x.test", "b@y.test"])
        #expect(r[0].displayName == "Last, First")
        #expect(r[1].displayName == "Bob")
    }

    @Test func group_mixed_with_plain_mailboxes() throws {
        let r = AddressParser.parse("Team: a@x.test;, c@z.test")
        #expect(r.map(\.address) == ["a@x.test", "c@z.test"])
        let m = AddressParser.parse("first@w.test, Team: a@x.test, b@y.test; , Empty:;, c@z.test")
        #expect(m.map(\.address) == ["first@w.test", "a@x.test", "b@y.test", "c@z.test"])
    }

    @Test func quoted_colon_display_name_is_not_a_group() throws {
        let single = AddressParser.parse("\"a:b\" <x@y.test>")
        try #require(single.count == 1)
        #expect(single[0].displayName == "a:b")
        #expect(single[0].address == "x@y.test")
        let r = AddressParser.parse("\"Re: x; y\" <x@y.test>, Team: c@z.test;")
        #expect(r.map(\.address) == ["x@y.test", "c@z.test"])
        #expect(r[0].displayName == "Re: x; y")
    }

    @Test func colon_in_nested_comment_is_not_a_group() throws {
        let r = AddressParser.parse("a@x.test (outer (inner: x;) tail), Team (the (crew: z;) list): b@y.test;")
        #expect(r.map(\.address) == ["a@x.test", "b@y.test"])
    }

    @Test func colon_inside_angle_brackets_is_not_a_group() throws {
        let r = AddressParser.parse("Bob <b:c@y.test>, Team: d@z.test;")
        #expect(r.map(\.address) == ["b:c@y.test", "d@z.test"])
        #expect(r[0].displayName == "Bob")
    }

    @Test func semicolon_inside_angle_brackets_does_not_close_group() throws {
        let r = AddressParser.parse("Team: <a;b@x.test>, c@y.test;")
        #expect(r.map(\.address) == ["a;b@x.test", "c@y.test"])
    }

    @Test func ipv6_domain_literal_colons_are_not_a_group() throws {
        let bare = AddressParser.parse("user@[IPv6:2001:db8::1]")
        #expect(bare.map(\.address) == ["user@[IPv6:2001:db8::1]"])
        let angled = AddressParser.parse("Bob <user@[IPv6:2001:db8::1]>, c@z.test")
        #expect(angled.map(\.address) == ["user@[IPv6:2001:db8::1]", "c@z.test"])
        #expect(angled[0].displayName == "Bob")
        let grouped = AddressParser.parse("Team: user@[IPv6:2001:db8::1];")
        #expect(grouped.map(\.address) == ["user@[IPv6:2001:db8::1]"])
    }

    @Test func unterminated_group_keeps_members() throws {
        let r = AddressParser.parse("Team: a@x.test, b@y.test")
        #expect(r.map(\.address) == ["a@x.test", "b@y.test"])
    }

    @Test func adjacent_groups_without_comma() throws {
        let r = AddressParser.parse("A:a@x.test;B:b@y.test;")
        #expect(r.map(\.address) == ["a@x.test", "b@y.test"])
    }

    @Test func rfc5322_a1_2_mailbox_forms() throws {
        let to = AddressParser.parse("Mary Smith <mary@x.test>, jdoe@example.org, Who? <one@y.test>")
        #expect(to.map(\.address) == ["mary@x.test", "jdoe@example.org", "one@y.test"])
        #expect(to.map(\.displayName) == ["Mary Smith", nil, "Who?"])
        let cc = AddressParser.parse(#"<boss@nil.test>, "Giant; \"Big\" Box" <sysservices@example.net>"#)
        #expect(cc.map(\.address) == ["boss@nil.test", "sysservices@example.net"])
        #expect(cc.map(\.displayName) == [nil, #"Giant; "Big" Box"#])
        #expect(AddressParser.parse(#""Joe Q. Public" <john.q.public@example.com>"#)[0].displayName == "Joe Q. Public")
    }

    @Test func rfc5322_a1_3_groups() throws {
        let to = AddressParser.parse("A Group:Ed Jones <c@a.test>,joe@where.test,John <jdoe@one.test>;")
        #expect(to.map(\.address) == ["c@a.test", "joe@where.test", "jdoe@one.test"])
        #expect(to.map(\.displayName) == ["Ed Jones", nil, "John"])
        #expect(AddressParser.parse("Undisclosed recipients:;").isEmpty)
    }

    @Test func rfc5322_a5_group_with_comments_and_fws() throws {
        let to = AddressParser.parse(
            "A Group(Some people)     :Chris Jones <c@(Chris's host.)public.example>,"
                + "         joe@example.org,  John <jdoe@one.test> (my dear friend); (the end of the group)"
        )
        #expect(to.map(\.address) == ["c@public.example", "joe@example.org", "jdoe@one.test"])
        #expect(to.map(\.displayName) == ["Chris Jones", nil, "John"])
        #expect(AddressParser.parse("(Empty list)(start)Hidden recipients  :(nobody(that I know))  ;").isEmpty)
    }

    @Test func rfc5322_a5_comment_with_quoted_pair() throws {
        let from = AddressParser.parse(#"Pete(A nice \) chap) <pete(his account)@silly.test(his host)>"#)
        #expect(from.map(\.address) == ["pete@silly.test"])
        #expect(from.map(\.displayName) == ["Pete"])
    }

    @Test func rfc5322_a6_obsolete_addr_spec() throws {
        let to = AddressParser.parse("Mary Smith <@node.test:mary@example.net>, , jdoe@test  . example")
        #expect(to.map(\.address) == ["mary@example.net", "jdoe@test.example"])
        #expect(to.map(\.displayName) == ["Mary Smith", nil])
        #expect(AddressParser.parse("John Doe <jdoe@machine(comment).  example>").map(\.address) == ["jdoe@machine.example"])
        #expect(AddressParser.parse("<@a.test,@b.test:user@c.test>").map(\.address) == ["user@c.test"])
        #expect(AddressParser.parse(#"<"john  doe" @ example . test>"#).map(\.address) == [#""john  doe"@example.test"#])
    }

    @Test func display_name_whitespace_runs_read_as_one_space() throws {
        let r = AddressParser.parse("Mary \t  Smith <m@x.test>, John (middle) Doe <j@x.test>, \"Quoted   Spaces\" <q@x.test>")
        #expect(r.map(\.displayName) == ["Mary Smith", "John Doe", "Quoted   Spaces"])
    }

    @Test func double_quote_inside_comment_is_plain_text() throws {
        let r = AddressParser.parse(#"Bob (says "hi) <b@y.test>, c@z.test"#)
        #expect(r.map(\.address) == ["b@y.test", "c@z.test"])
        #expect(r[0].displayName == "Bob")
    }

    @Test func mailbox_after_group_semicolon_without_comma() throws {
        let r = AddressParser.parse("Team: a@x.test; b@y.test")
        #expect(r.map(\.address) == ["a@x.test", "b@y.test"])
    }
}
