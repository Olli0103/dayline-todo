#if os(macOS)
import ServiceManagement
import Testing
@testable import OpenTodo

/// Open at Login in the Mac's Settings (audit F-8), against a stand-in for `SMAppService`.
@Suite("Open at Login")
@MainActor
struct OpenAtLoginTests {
    @MainActor
    private final class Service: LoginItemService {
        var status: SMAppService.Status
        /// What `register()` leaves: System Settings may still have to allow it.
        var registered = SMAppService.Status.enabled
        var fails = false

        init(_ status: SMAppService.Status) { self.status = status }

        func register() throws {
            if fails { throw CocoaError(.featureUnsupported) }
            status = registered
        }

        func unregister() throws {
            if fails { throw CocoaError(.featureUnsupported) }
            status = .notRegistered
        }
    }

    @Test("The switch registers and unregisters the app")
    func switchRegisters() {
        let service = Service(.notRegistered)
        let model = OpenAtLoginModel(service: service)
        #expect(!model.opensAtLogin)
        model.opensAtLogin = true
        #expect(service.status == .enabled)
        #expect(model.opensAtLogin)
        model.opensAtLogin = false
        #expect(service.status == .notRegistered)
        #expect(!model.opensAtLogin)
    }

    @Test("Waiting for approval, the switch stays on and says where to allow it")
    func requiresApproval() {
        let service = Service(.notRegistered)
        service.registered = .requiresApproval
        let model = OpenAtLoginModel(service: service)
        model.opensAtLogin = true
        #expect(model.opensAtLogin)
        #expect(model.needsApproval)
    }

    @Test("The state is read again: System Settings may have changed it")
    func refresh() {
        let service = Service(.enabled)
        let model = OpenAtLoginModel(service: service)
        service.status = .notRegistered
        #expect(model.opensAtLogin)
        model.refresh()
        #expect(!model.opensAtLogin)
    }

    @Test("A change that fails leaves the switch as System Settings has it")
    func failure() {
        let service = Service(.notRegistered)
        service.fails = true
        let model = OpenAtLoginModel(service: service)
        model.opensAtLogin = true
        #expect(!model.opensAtLogin)
        #expect(model.failed)
    }
}
#endif
