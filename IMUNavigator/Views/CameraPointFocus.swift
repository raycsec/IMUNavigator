import ARKit
import AVFoundation
import Foundation

/// Use only the AR configuration's own primary capture device. No capture session,
/// permission prompt, lens switch, focus lock, exposure change or camera-frame storage.
private nonisolated final class ARFocusLens:CameraFocusLens,@unchecked Sendable {
    private let device:AVCaptureDevice
    init(_ device:AVCaptureDevice) { self.device=device }
    var identity:ObjectIdentifier { ObjectIdentifier(device) }
    var selectable:Bool { device.isConnected && device.position == .back && device.isFocusPointOfInterestSupported && device.isFocusModeSupported(.continuousAutoFocus) }
    var continuous:Bool { device.focusMode == .continuousAutoFocus }
    var point:CGPoint {
        get { device.focusPointOfInterest }
        set { device.focusPointOfInterest=newValue }
    }
    func lock() throws { try device.lockForConfiguration() }
    func unlock() { device.unlockForConfiguration() }
    func resumeContinuous() { device.focusMode = .continuousAutoFocus }
}

extension CameraPointFocus {
    nonisolated convenience init() {
        self.init(authorized:{ AVCaptureDevice.authorizationStatus(for:.video) == .authorized },
            device:{ ARWorldTrackingConfiguration.configurableCaptureDeviceForPrimaryCamera.map(ARFocusLens.init) })
    }
}
