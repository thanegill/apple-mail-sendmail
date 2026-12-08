import Foundation
import SendmailCore
import Testing

private final class FakePermissionProbe: PermissionProbe {
    let accessibility: Bool
    /// One answer per Automation check; the last one repeats.
    let automationAnswers: [Int]
    let mail: MailWorkspace
    private(set) var accessibilityChecks = 0
    private(set) var mailRunningAtEachAutomationCheck: [Bool] = []

    init(accessibility: Bool, automation: [Int], mail: MailWorkspace) {
        self.accessibility = accessibility
        self.automationAnswers = automation
        self.mail = mail
    }

    func accessibilityGranted() -> Bool {
        accessibilityChecks += 1
        return accessibility
    }

    func mailAutomationStatus() -> Int {
        mailRunningAtEachAutomationCheck.append(mail.runningMailPID() != nil)
        let index = min(mailRunningAtEachAutomationCheck.count, automationAnswers.count) - 1
        return automationAnswers[index]
    }
}

private struct UnlaunchableMail: MailWorkspace {
    func runningMailPID() -> Int32? { nil }
    func launchMail(timeout: TimeInterval) throws { throw DeliveryError("Launch Services cannot find Mail (com.apple.mail)") }
    func open(_ url: URL, timeout: TimeInterval) throws { throw DeliveryError("unexpected open") }
}

private func check(accessibility: Bool = true, automation: [Int] = [0], mail: FakeMail = FakeMail(), osMajorVersion: Int = 27) -> (PermissionReport, FakePermissionProbe) {
    let probe = FakePermissionProbe(accessibility: accessibility, automation: automation, mail: mail)
    return (PermissionCheck.run(probe: probe, workspace: mail, clock: mail, osMajorVersion: osMajorVersion), probe)
}

private let automationPane = "System Settings > Privacy & Security > Automation"

@Suite struct PermissionCheckTests {
    @Test func both_granted_exits_0_with_no_fixes() throws {
        let (report, probe) = check()
        #expect(report.accessibilityGranted == true)
        #expect(report.automation == .granted)
        #expect(report.exitCode == .ok)
        #expect(probe.accessibilityChecks == 1)
        #expect(report.text.contains("Accessibility, for every message:      granted"), "\(report.text)")
        #expect(report.text.contains("Automation for Mail, only for --no-ui: granted"), "\(report.text)")
        #expect(report.text.contains("Everything apple-mail-sendmail needs is granted."), "\(report.text)")
        #expect(!report.text.contains("To fix:"), "\(report.text)")
    }

    @Test func missing_accessibility_exits_78_and_names_device_control_and_data_access_on_macos_27() throws {
        let (report, probe) = check(accessibility: false, osMajorVersion: 27)
        #expect(report.exitCode == .config)
        try #require(probe.mailRunningAtEachAutomationCheck.count == 1)
        #expect(report.text.contains("Accessibility, for every message:      NOT GRANTED"), "\(report.text)")
        #expect(report.text.contains("- Accessibility, needed for every message: open\n    System Settings > Privacy & Security > Device Control and Data Access\n"), "\(report.text)")
        #expect(!report.text.contains("- Automation for Mail"), "Automation is granted and needs no fix:\n\(report.text)")
    }

    @Test func missing_accessibility_names_the_accessibility_pane_before_macos_27() throws {
        let (report, _) = check(accessibility: false, osMajorVersion: 26)
        #expect(report.text.contains("- Accessibility, needed for every message: open\n    System Settings > Privacy & Security > Accessibility\n"), "\(report.text)")
        #expect(!report.text.contains("Device Control and Data Access"), "\(report.text)")
    }

    @Test func denied_automation_exits_78_and_names_the_automation_pane() throws {
        let (report, _) = check(automation: [-1743])
        #expect(report.automation == .denied)
        #expect(report.exitCode == .config)
        #expect(report.text.contains("Automation for Mail, only for --no-ui: NOT GRANTED (-1743)"), "\(report.text)")
        #expect(report.text.contains("- Automation for Mail, needed only for --no-ui: open\n    \(automationPane)\n"), "\(report.text)")
        #expect(report.text.contains("under the app that runs apple-mail-sendmail, turn on Mail."), "\(report.text)")
        #expect(report.text.contains("\n    apple-mail-sendmail --check-permissions\n"), "\(report.text)")
        #expect(!report.text.contains("- Accessibility, needed"), "\(report.text)")
    }

    @Test func automation_not_asked_yet_is_not_granted() throws {
        let (report, _) = check(automation: [-1744])
        #expect(report.automation == .notAsked)
        #expect(report.exitCode == .config)
        #expect(report.text.contains("macOS has not asked yet (-1744)"), "\(report.text)")
        #expect(report.text.contains(automationPane), "\(report.text)")
    }

    @Test func both_missing_lists_both_fixes() throws {
        let (report, _) = check(accessibility: false, automation: [-1743])
        #expect(report.exitCode == .config)
        #expect(report.text.contains("- Accessibility, needed") && report.text.contains("- Automation for Mail"), "\(report.text)")
    }

    @Test func starts_mail_without_activating_it_before_the_automation_check() throws {
        let mail = FakeMail()
        mail.mailRunning = false
        let (report, probe) = check(mail: mail)
        #expect(report.automation == .granted)
        #expect(mail.launches == 1)
        #expect(mail.openedURLs.isEmpty, "the check must open nothing in Mail")
        #expect(mail.axCalls == 0)
        #expect(probe.mailRunningAtEachAutomationCheck == [true])
    }

    @Test func does_not_launch_a_running_mail() throws {
        let mail = FakeMail()
        _ = check(mail: mail)
        #expect(mail.launches == 0)
    }

    @Test func retries_while_a_just_launched_mail_is_not_answering() throws {
        let mail = FakeMail()
        mail.mailRunning = false
        let (report, probe) = check(automation: [-600, -609, 0], mail: mail)
        #expect(report.automation == .granted)
        #expect(report.exitCode == .ok)
        try #require(probe.mailRunningAtEachAutomationCheck.count == 3)
    }

    @Test func gives_up_when_mail_never_answers() throws {
        let mail = FakeMail()
        let (report, probe) = check(automation: [-600], mail: mail)
        #expect(report.automation == .mailNotAnswering(-600))
        #expect(report.exitCode == .config)
        #expect(mail.now >= 10 && mail.now < 10.5, "gave up after \(mail.now)s")
        #expect(probe.mailRunningAtEachAutomationCheck.count > 2)
        #expect(report.text.contains("UNKNOWN: Mail did not answer (-600)"), "\(report.text)")
        #expect(report.text.contains("- Automation for Mail could not be checked."), "\(report.text)")
    }

    @Test func mail_that_cannot_start_is_reported_without_an_automation_check() throws {
        let clock = FakeMail()
        let mail = UnlaunchableMail()
        let probe = FakePermissionProbe(accessibility: true, automation: [0], mail: mail)
        let report = PermissionCheck.run(probe: probe, workspace: mail, clock: clock, osMajorVersion: 27)
        #expect(report.automation == .mailDidNotStart("Launch Services cannot find Mail (com.apple.mail)"))
        #expect(report.exitCode == .config)
        #expect(probe.mailRunningAtEachAutomationCheck.isEmpty)
        #expect(report.text.contains("UNKNOWN: Mail did not start"), "\(report.text)")
        #expect(report.text.contains("Launch Services cannot find Mail"), "\(report.text)")
    }

    @Test func unexpected_automation_status_is_not_granted() throws {
        let (report, _) = check(automation: [-50])
        #expect(report.automation == .failed(-50))
        #expect(report.exitCode == .config)
        #expect(report.text.contains("UNKNOWN: the check failed (-50)"), "\(report.text)")
    }

    @Test func report_explains_the_responsible_process_and_sends_nothing() throws {
        for (accessibility, automation) in [(true, 0), (false, -1743)] {
            let (report, _) = check(accessibility: accessibility, automation: [automation])
            #expect(report.text.hasPrefix("apple-mail-sendmail permission check (nothing is sent)"), "\(report.text)")
            #expect(report.text.contains("macOS charges both grants to the responsible process"), "\(report.text)")
            #expect(report.text.contains("no\npublic API that names the responsible process"), "\(report.text)")
        }
    }
}
