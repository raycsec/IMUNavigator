import Foundation

/// UI policy only: never infer a grant from an app preference or a hardware capability.
enum PhonePrivacyState: String, Equatable, Sendable {
    case undecided, allowed, whileUsing, always, limited, denied, restricted, unsupported, unknown, servicesOff
    enum Action: Equatable { case request, settings, none }
    var action: Action {
        switch self {
        case .undecided: .request
        case .denied, .limited: .settings
        default: .none
        }
    }
    var titleKey: String {
        switch self {
        case .undecided: "尚未询问"
        case .allowed: "已允许"
        case .whileUsing: "使用期间允许"
        case .always: "始终允许"
        case .limited: "部分允许"
        case .denied: "已拒绝"
        case .restricted: "受系统限制"
        case .unsupported: "此设备不支持"
        case .unknown: "系统未提供状态"
        case .servicesOff: "设备定位服务已关闭或不可用"
        }
    }
    static func location(_ reported:Self,global:Bool?) -> Self {
        if reported == .denied || reported == .undecided {
            if global == false { return .servicesOff }
            if reported == .denied && global == nil { return .unknown }
        }
        return reported
    }
    var locationGranted: Bool { self == .always || self == .whileUsing }
}
