import AppKit
import ServiceManagement
import XCTest
@testable import MacNetViewer

final class LoginItemTests: XCTestCase {
    private final class FakeService: LoginItemService {
        var status = SMAppService.Status.notRegistered
        var afterRegistration = SMAppService.Status.enabled
        var shouldFail = false
        var requests: [Bool] = []

        func register() throws {
            requests.append(true)
            if shouldFail { throw CocoaError(.fileWriteNoPermission) }
            status = afterRegistration
        }

        func unregister() throws {
            requests.append(false)
            if shouldFail { throw CocoaError(.fileWriteNoPermission) }
            status = .notRegistered
        }
    }

    func testOnlyLoginLaunchSuppressesMonitor() {
        let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass),
            eventID: AEEventID(kAEOpenApplication), targetDescriptor: nil,
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        XCTAssertEqual(LaunchMode(event: event, loginEnabled: true), .monitor)
        XCTAssertEqual(LaunchMode(event: event, loginEnabled: false), .monitor)
        event.setParam(NSAppleEventDescriptor(enumCode: keyAELaunchedAsLogInItem), forKeyword: keyAEPropData)
        XCTAssertEqual(LaunchMode(event: event, loginEnabled: false), .menuBar)
    }

    func testMissingEventUsesRegistrationAsFallback() {
        XCTAssertEqual(LaunchMode(event: nil, loginEnabled: false), .monitor)
        XCTAssertEqual(LaunchMode(event: nil, loginEnabled: true), .menuBar)
    }

    func testReadingDoesNotRegisterAndChangesAreReversible() {
        let service = FakeService()
        XCTAssertFalse(LoginItemState.read(service).registered)
        XCTAssertTrue(service.requests.isEmpty)
        XCTAssertEqual(LoginItemState.read(service, setting: true).status, .enabled)
        XCTAssertTrue(LoginItemState.read(service, setting: true).registered)
        XCTAssertFalse(LoginItemState.read(service, setting: false).registered)
        XCTAssertEqual(service.requests, [true, false])
    }

    func testFirstRegistrationWhenLoginItemIsNotFound() {
        let service = FakeService()
        service.status = .notFound
        XCTAssertFalse(LoginItemState.read(service).registered)
        XCTAssertEqual(LoginItemState.read(service, setting: true).status, .enabled)
        XCTAssertEqual(service.requests, [true])
    }

    func testNoSilentSuccessWhenMacOSDoesNotApplyChange() {
        let service = FakeService()
        service.afterRegistration = .notFound
        let result = LoginItemState.read(service, setting: true)
        XCTAssertNotNil(result.error)
        XCTAssertFalse(result.registered)
    }

    func testPendingApprovalAndExternalChanges() {
        let service = FakeService()
        service.afterRegistration = .requiresApproval
        XCTAssertEqual(LoginItemState.read(service, setting: true).status, .requiresApproval)
        service.status = .enabled
        XCTAssertEqual(LoginItemState.read(service).status, .enabled)
        service.status = .notRegistered
        XCTAssertFalse(LoginItemState.read(service).registered)
        XCTAssertEqual(service.requests, [true])
    }

    func testErrorReflectsRealRegistrationState() {
        let service = FakeService()
        service.shouldFail = true
        let rejected = LoginItemState.read(service, setting: true)
        XCTAssertNotNil(rejected.error)
        XCTAssertFalse(rejected.registered)
        service.status = .enabled
        let stillEnabled = LoginItemState.read(service, setting: false)
        XCTAssertNotNil(stillEnabled.error)
        XCTAssertTrue(stillEnabled.registered)
    }
}
