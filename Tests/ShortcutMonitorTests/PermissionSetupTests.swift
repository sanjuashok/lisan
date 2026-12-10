import XCTest
@testable import VoiceBar

final class PermissionSetupTests: XCTestCase {
    func testReadyAppDoesNotShowPermissionRows() {
        XCTAssertEqual(LisanPermission.missing(microphoneGranted: true,
                                               accessibilityGranted: true,
                                               needsInputMonitoring: false), [])
    }

    func testMissingPermissionsOnlyInSetupOrder() {
        XCTAssertEqual(LisanPermission.missing(microphoneGranted: false,
                                               accessibilityGranted: false,
                                               needsInputMonitoring: true),
                       [.microphone, .accessibility, .inputMonitoring])
        XCTAssertEqual(LisanPermission.missing(microphoneGranted: true,
                                               accessibilityGranted: false,
                                               needsInputMonitoring: false),
                       [.accessibility])
        XCTAssertEqual(LisanPermission.missing(microphoneGranted: true,
                                               accessibilityGranted: true,
                                               needsInputMonitoring: true),
                       [.inputMonitoring])
    }

    func testEachPermissionOpensItsOwnPrivacyPane() {
        XCTAssertEqual(LisanPermission.allCases.map { $0.settingsURL.query },
                       ["Privacy_Microphone", "Privacy_Accessibility", "Privacy_ListenEvent"])
    }
}
