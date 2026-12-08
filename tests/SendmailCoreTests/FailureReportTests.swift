import Foundation
import SendmailCore
import Testing

private struct OtherError: Error {}

@Suite struct FailureReportTests {
    @Test func automation_denied_keeps_the_automation_wording_and_exits_config() throws {
        let report = FailureReport(AppleEventError(code: -1743, message: "Not authorized to send Apple events to Mail."))
        #expect(report.exitCode == .config)
        #expect(report.message == "Mail.app automation denied. --no-ui drives Mail with Apple Events, which needs Automation for Mail: grant it in System Settings → Privacy & Security → Automation, or run without --no-ui, which needs Accessibility instead. (Not authorized to send Apple events to Mail.)")
    }

    @Test func send_without_a_subject_is_a_data_error_that_names_the_way_out() throws {
        let report = FailureReport(SendNeedsSubject())
        #expect(report.exitCode == .dataErr)
        #expect(report.exitCode.rawValue == 65)
        #expect(report.message.hasPrefix("--send needs a non-empty Subject: Mail holds a message without one for a confirmation it can't show from here, so it would not be sent."), "\(report.message)")
        #expect(report.message.contains("leave out --send to get a draft"), "\(report.message)")
    }

    @Test func html_with_no_ui_is_a_usage_error_that_names_the_way_out() throws {
        let report = FailureReport(HTMLNeedsUI())
        #expect(report.exitCode == .usage)
        #expect(report.message.hasPrefix("--no-ui (or SENDMAIL_NO_UI=1) cannot deliver a message with an HTML body"), "\(report.message)")
        #expect(report.message.contains("Nothing was sent."), "\(report.message)")
    }

    @Test func mail_not_running_is_a_temporary_failure_naming_minus_600() throws {
        let report = FailureReport(AppleEventError(code: -600, message: "procNotFound"))
        #expect(report.exitCode == .tempFail)
        #expect(report.message.contains("Mail.app is not running"), "\(report.message)")
        #expect(report.message.contains("(-600)"), "\(report.message)")
    }

    @Test func other_apple_event_errors_name_their_code_and_exit_oserr() throws {
        let report = FailureReport(AppleEventError(code: -10000, message: "Apple event handler failed."))
        #expect(report.exitCode == .osErr)
        #expect(report.message == "Mail.app rejected the message (-10000): Apple event handler failed.")
    }

    @Test func accessibility_denied_exits_config_with_its_own_message() throws {
        let denied = AccessibilityNotGranted(osMajorVersion: 27)
        let report = FailureReport(denied)
        #expect(report.exitCode == .config)
        #expect(report.message == denied.description)
    }

    @Test func delivery_errors_print_their_message_and_exit_oserr() throws {
        let report = FailureReport(DeliveryError("Compose window did not appear after Send Again within 5s"))
        #expect(report == FailureReport(DeliveryError("Compose window did not appear after Send Again within 5s")))
        #expect(report.exitCode == .osErr)
        #expect(report.message == "Compose window did not appear after Send Again within 5s")
    }

    @Test func reply_carrying_an_error_number_throws_it() throws {
        let reply = NSAppleEventDescriptor.record()
        reply.setDescriptor(NSAppleEventDescriptor(int32: -1728), forKeyword: fourCC("errn"))
        reply.setDescriptor(NSAppleEventDescriptor(string: "Can't get outgoing message id 7."), forKeyword: fourCC("errs"))
        var thrown: AppleEventError?
        do {
            _ = try SystemAppleEventSender.checked(reply)
        } catch let error as AppleEventError {
            thrown = error
        }
        #expect(thrown == AppleEventError(code: -1728, message: "Can't get outgoing message id 7."))
    }

    @Test func reply_without_an_error_number_passes_through() throws {
        let reply = NSAppleEventDescriptor.record()
        reply.setDescriptor(NSAppleEventDescriptor(boolean: true), forKeyword: fourCC("----"))
        let passed = try SystemAppleEventSender.checked(reply)
        #expect(passed === reply)
        let zero = NSAppleEventDescriptor.record()
        zero.setDescriptor(NSAppleEventDescriptor(int32: 0), forKeyword: fourCC("errn"))
        let passedZero = try SystemAppleEventSender.checked(zero)
        #expect(passedZero === zero)
    }

    @Test func unknown_errors_exit_oserr() throws {
        #expect(FailureReport(OtherError()).exitCode == .osErr)
    }
}
