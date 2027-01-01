import AppKit
import ServiceManagement

/// 登录时自动打开。开关状态由系统保存，用户也能在“系统设置”里改，所以每次都向系统查询，不自己另存一份。
@MainActor
enum LoginItem {
    static var status: SMAppService.Status { SMAppService.mainApp.status }

    /// 成功返回 nil，否则返回系统给出的原因。
    static func set(_ on: Bool) -> String? {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            log.notice("login item on=\(on) status=\(status.rawValue)")
            return nil
        } catch {
            log.error("login item on=\(on) status=\(status.rawValue) error=\(error.localizedDescription, privacy: .public)")
            // 已经登记、只差用户在“系统设置”里允许时，界面会另外提示。
            return status == .requiresApproval ? nil : error.localizedDescription
        }
    }

    /// 这次是不是登录时由系统打开的。只能在 applicationDidFinishLaunching 里读取。
    static var openedAtLogin: Bool {
        guard let e = NSAppleEventManager.shared().currentAppleEvent, e.eventID == AEEventID(kAEOpenApplication) else { return false }
        return e.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
    }
}
