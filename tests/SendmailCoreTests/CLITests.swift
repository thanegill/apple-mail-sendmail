import Foundation
import SendmailCore
import Testing

private func expectUsageError(
    _ argv: [String],
    containing expectedFragment: String,
    sourceLocation: SourceLocation = #_sourceLocation
) throws {
    do {
        _ = try CLI.parse(argv, env: [:])
    } catch let CLIError.usage(message) {
        #expect(message.contains(expectedFragment),
                "usage message '\(message)' lacks '\(expectedFragment)'", sourceLocation: sourceLocation)
        return
    }
    Issue.record("expected usage error for \(argv), got success", sourceLocation: sourceLocation)
}

@Suite struct CLITests {
    @Test func dashT_sets_readRecipientsFromHeaders() throws {
        let opts = try CLI.parse(["-t"], env: [:])
        #expect(opts.readRecipientsFromHeaders)
        #expect(!opts.send)
    }

    @Test func combined_ti_short_flags() throws {
        let opts = try CLI.parse(["-ti"], env: [:])
        #expect(opts.readRecipientsFromHeaders)
    }

    @Test func dashf_separate_arg() throws {
        let opts = try CLI.parse(["-f", "alice@example.com"], env: [:])
        #expect(opts.fromAddress == "alice@example.com")
    }

    @Test func dashf_attached_arg() throws {
        let opts = try CLI.parse(["-falice@example.com"], env: [:])
        #expect(opts.fromAddress == "alice@example.com")
    }

    @Test func capital_F_full_name() throws {
        let opts = try CLI.parse(["-F", "Alice Author", "-f", "a@x.com"], env: [:])
        #expect(opts.fromName == "Alice Author")
        #expect(opts.fromAddress == "a@x.com")
    }

    @Test func send_flag() throws {
        let opts = try CLI.parse(["--send"], env: [:])
        #expect(opts.send)
    }

    @Test func env_var_triggers_send() throws {
        let opts = try CLI.parse([], env: ["SENDMAIL_SEND": "1"])
        #expect(opts.send)
    }

    @Test func no_ui_is_off_by_default() throws {
        let opts = try CLI.parse(["-t"], env: ["SENDMAIL_NO_UI": "0", "SENDMAIL_SEND": "1"])
        #expect(!opts.noUI)
    }

    @Test func no_ui_flag() throws {
        let opts = try CLI.parse(["-t", "--no-ui", "u@x.com"], env: [:])
        #expect(opts.noUI)
        #expect(!opts.send, "--no-ui must not imply --send")
        #expect(opts.recipients == ["u@x.com"])
    }

    @Test func env_var_triggers_no_ui() throws {
        let opts = try CLI.parse([], env: ["SENDMAIL_NO_UI": "1"])
        #expect(opts.noUI)
        #expect(!opts.send)
    }

    @Test func no_ui_misspelled_is_a_usage_error() throws {
        try expectUsageError(["--noui"], containing: "unknown option: --noui")
    }

    @Test func help_text_says_send_needs_a_subject() throws {
        let h = CLI.helpText()
        let sendRow = h.components(separatedBy: "\n  --no-ui ").first?.components(separatedBy: "\n  --send ").last ?? ""
        let flattened = sendRow.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        #expect(flattened.contains("needs a non-empty Subject; without one the binary exits 65"), "missing the Subject rule in --send:\n\(h)")
    }

    @Test func help_text_documents_no_ui_and_its_quoting() throws {
        let h = CLI.helpText()
        #expect(h.contains("[--no-ui]"), "missing --no-ui in USAGE:\n\(h)")
        #expect(h.contains("SENDMAIL_NO_UI=1"), "missing SENDMAIL_NO_UI env var")
        #expect(h.contains("FB11734014"), "--no-ui must warn that Mail quotes the body")
        #expect(h.contains("(exit 64)"), "--no-ui must say an HTML message is refused")
    }

    @Test func positional_recipients() throws {
        let opts = try CLI.parse(["a@x.com", "b@y.com"], env: [:])
        #expect(opts.recipients == ["a@x.com", "b@y.com"])
    }

    @Test func noop_flags_swallowed() throws {
        let opts = try CLI.parse(["-i", "-oi", "-bm", "-oem", "-OFoo=bar", "-q30m", "-t"], env: [:])
        #expect(opts.readRecipientsFromHeaders)
    }

    @Test func O_with_separate_arg() throws {
        let opts = try CLI.parse(["-O", "Foo=bar", "-t"], env: [:])
        #expect(opts.readRecipientsFromHeaders)
    }

    @Test func C_with_separate_arg() throws {
        let opts = try CLI.parse(["-C", "/etc/mail.cf", "user@host"], env: [:])
        #expect(opts.recipients == ["user@host"])
    }

    @Test func C_with_attached_value_does_not_consume_next_arg() throws {
        let opts = try CLI.parse(["-C/etc/mail.cf", "user@host"], env: [:])
        #expect(opts.recipients == ["user@host"])
    }

    @Test func dashB_consumes_separate_value_not_recipient() throws {
        let opts = try CLI.parse(["-B", "8BITMIME", "user@x.com"], env: [:])
        #expect(opts.recipients == ["user@x.com"])
    }

    @Test func dashN_consumes_separate_value_not_recipient() throws {
        let opts = try CLI.parse(["-N", "never", "user@x.com"], env: [:])
        #expect(opts.recipients == ["user@x.com"])
    }

    @Test func dashv_takes_no_value() throws {
        let opts = try CLI.parse(["-v", "user@x.com"], env: [:])
        #expect(opts.recipients == ["user@x.com"])
    }

    @Test func dashn_takes_no_value() throws {
        let opts = try CLI.parse(["-n", "user@x.com"], env: [:])
        #expect(opts.recipients == ["user@x.com"])
        #expect(!opts.readRecipientsFromHeaders)
    }

    @Test func dashv_and_dashn_alone_parse() throws {
        let verbose = try CLI.parse(["-v"], env: [:])
        #expect(!verbose.readRecipientsFromHeaders)
        #expect(verbose.recipients == [])
        let noAliasing = try CLI.parse(["-n"], env: [:])
        #expect(!noAliasing.readRecipientsFromHeaders)
        #expect(noAliasing.recipients == [])
    }

    @Test func dashv_and_dashn_do_not_swallow_rest_of_cluster() throws {
        // sendmail's getopt string ("...N:nO:...V:vX:") gives -v and -n no
        // value, so -vt must still set -t.
        for cluster in ["-vt", "-nt", "-tv", "-tn", "-vti"] {
            let opts = try CLI.parse([cluster, "user@x.com"], env: [:])
            #expect(opts.readRecipientsFromHeaders, "\(cluster) dropped -t")
            #expect(opts.recipients == ["user@x.com"], "\(cluster) recipients: \(opts.recipients)")
        }
    }

    @Test func attached_only_flags_still_parse() throws {
        let opts = try CLI.parse(["-oi", "-bm", "user@x.com"], env: [:])
        #expect(opts.recipients == ["user@x.com"])
    }

    @Test func double_dash_ends_options() throws {
        let opts = try CLI.parse(["--", "-not-a-flag@x.com"], env: [:])
        #expect(opts.recipients == ["-not-a-flag@x.com"])
    }

    @Test func unknown_long_flag_throws() throws {
        #expect(throws: (any Error).self) { _ = try CLI.parse(["--nope"], env: [:]) }
    }

    @Test func unknown_short_flag_throws() throws {
        #expect(throws: (any Error).self) { _ = try CLI.parse(["-z"], env: [:]) }
    }

    @Test func dashh_hop_count_separate_value_ignored() throws {
        // -h is sendmail's hop count: it must not show help (exit 0 without
        // delivering) nor turn N into a recipient.
        let opts = try CLI.parse(["-h", "20", "rcpt@x.test"], env: [:])
        #expect(opts.infoRequest == nil)
        #expect(opts.recipients == ["rcpt@x.test"])
    }

    @Test func dashh_hop_count_attached_value_ignored() throws {
        let opts = try CLI.parse(["-h20", "rcpt@x.test"], env: [:])
        #expect(opts.infoRequest == nil)
        #expect(opts.recipients == ["rcpt@x.test"])
    }

    @Test func dashth_cluster_takes_hop_count_from_next_arg() throws {
        let opts = try CLI.parse(["-th", "20", "rcpt@x.test"], env: [:])
        #expect(opts.readRecipientsFromHeaders)
        #expect(opts.infoRequest == nil)
        #expect(opts.recipients == ["rcpt@x.test"])
    }

    @Test func dashh_without_value_is_usage_error() throws {
        try expectUsageError(["-h"], containing: "-h requires a hop count")
    }

    @Test func dashh_attached_non_numeric_is_usage_error() throws {
        try expectUsageError(["-ht", "rcpt@x.test"], containing: "bad hop count: t")
    }

    @Test func dashh_separate_non_numeric_is_usage_error() throws {
        try expectUsageError(["-h", "abc", "rcpt@x.test"], containing: "bad hop count: abc")
    }

    @Test func long_help_requests_help() throws {
        let opts = try CLI.parse(["--help"], env: [:])
        #expect(opts.infoRequest == .help)
    }

    @Test func help_wins_over_later_args() throws {
        let opts = try CLI.parse(["--help", "--nope", "user@x.com"], env: [:])
        #expect(opts.infoRequest == .help)
        #expect(opts.recipients == [])
    }

    @Test func version_flag_requests_version() throws {
        let opts = try CLI.parse(["--version"], env: [:])
        #expect(opts.infoRequest == .version)
    }

    @Test func check_permissions_flag_requests_the_permission_check() throws {
        let opts = try CLI.parse(["--check-permissions"], env: [:])
        #expect(opts.infoRequest == .checkPermissions)
    }

    @Test func check_permissions_wins_over_later_args() throws {
        let opts = try CLI.parse(["--check-permissions", "--send", "user@x.com"], env: ["SENDMAIL_SEND": "1"])
        #expect(opts.infoRequest == .checkPermissions)
        #expect(opts.recipients == [])
    }

    @Test func check_permissions_after_sendmail_flags_still_requests_it() throws {
        let opts = try CLI.parse(["-oi", "-t", "--check-permissions"], env: [:])
        #expect(opts.infoRequest == .checkPermissions)
    }

    @Test func check_permissions_misspelled_is_a_usage_error() throws {
        try expectUsageError(["--check-permission"], containing: "unknown option: --check-permission")
    }

    @Test func help_text_documents_check_permissions() throws {
        let h = CLI.helpText(programName: "sendmail")
        #expect(h.contains("       sendmail --check-permissions\n"), "missing the --check-permissions USAGE line")
        let optionLine = h.split(separator: "\n").first { $0.hasPrefix("  --check-permissions ") } ?? ""
        #expect(optionLine.contains("Report whether Accessibility"), "missing --check-permissions in OPTIONS:\n\(h)")
        #expect(h.contains("78 otherwise"), "the option must give its exit codes")
    }

    @Test func ordinary_parse_has_no_info_request() throws {
        let opts = try CLI.parse(["-t", "user@x.com"], env: [:])
        #expect(opts.infoRequest == nil)
    }

    @Test func dashf_missing_value_throws() throws {
        #expect(throws: (any Error).self) { _ = try CLI.parse(["-f"], env: [:]) }
    }

    @Test func help_text_has_sap_style_sections() throws {
        let h = CLI.helpText()
        #expect(h.contains("OVERVIEW:"), "missing OVERVIEW section")
        #expect(h.contains("USAGE:"), "missing USAGE section")
        #expect(h.contains("OPTIONS:"), "missing OPTIONS section")
        #expect(h.contains("ENVIRONMENT:"), "missing ENVIRONMENT section")
        #expect(h.contains("LEGACY FLAGS:"), "missing LEGACY FLAGS section")
    }

    @Test func help_text_uses_supplied_program_name() throws {
        let h = CLI.helpText(programName: "sendmail")
        #expect(h.contains("USAGE: sendmail "), "USAGE line did not honor programName")
        #expect(!h.contains("apple-mail-sendmail"), "default program name leaked despite override")
    }

    @Test func help_text_lists_all_real_options() throws {
        let h = CLI.helpText()
        #expect(h.contains("-t "), "missing -t in OPTIONS")
        #expect(h.contains("-f <addr>"), "missing -f <addr> in OPTIONS")
        #expect(h.contains("-F <name>"), "missing -F <name> in OPTIONS")
        #expect(h.contains("--send"), "missing --send in OPTIONS")
        #expect(h.contains("\n  --no-ui "), "missing --no-ui in OPTIONS")
        #expect(h.contains("--help"), "missing --help in OPTIONS")
        #expect(h.contains("--version"), "missing --version in OPTIONS")
    }

    @Test func help_text_lists_dashh_as_legacy_not_help() throws {
        let h = CLI.helpText()
        #expect(!h.contains("-h, --help"), "-h is the hop-count flag, not help")
        #expect(h.contains("-h <hops>"), "missing -h <hops> in LEGACY FLAGS")
    }

    @Test func help_text_lists_env_vars() throws {
        let h = CLI.helpText()
        #expect(h.contains("SENDMAIL_SEND=1"), "missing SENDMAIL_SEND env var")
        #expect(h.contains("SENDMAIL_DRY_RUN=1"), "missing SENDMAIL_DRY_RUN env var")
    }

    @Test func help_text_does_not_claim_binary_applies_font_prefs() throws {
        let h = CLI.helpText()
        #expect(!h.contains("Message font"), "help still claims Mail's Message font is applied")
        #expect(h.contains("CSS"), "help should say the HTML's own CSS is kept")
    }

    @Test func tempfail_exit_code_is_75() throws {
        #expect(ExitCode.tempFail.rawValue == 75)
        #expect(ExitCode.osErr.rawValue == 71)
    }

    @Test func help_text_wraps_long_descriptions() throws {
        // The single-line USAGE synopsis is exempt from the 80-column wrap.
        let h = CLI.helpText()
        for line in h.split(separator: "\n") {
            if line.hasPrefix("USAGE:") { continue }
            #expect(line.count <= 80, "line exceeds 80 cols: '\(line)' (\(line.count))")
        }
    }
}
