# Camera framing and focus — checks with no private trip data

The live camera tab displays ARKit's rear-camera pixels. The blue/amber route overlay is world-registered navigation data, not optical focus, and is suppressed in a vehicle. The separately rotatable depth inset inspects a point cloud with its own 3D camera. Its local-only mode aligns sensor axes to the current window orientation and uses one frame, not cabin motion as ground speed. The map has its own follow control.

- No tap: keep the session's automatic focus. On the real preview, **Choose Camera Focus Point**, then tap a visible target **while parked**. A marker means the app sent an autofocus-area request to the existing camera, not that a particular object is sharp. Unsupported hardware, unavailable/stale frames and configuration failures must not show a success marker. Press the same button to restore the original area. Background, rotation/resize or leaving this preview also invalidate the selection.
- Native geometry is [ARFrame.displayTransform](https://developer.apple.com/documentation/arkit/arframe/displaytransform(for:viewportsize:)); its inverse maps visible screen points to the sensor. The supported device is obtained from [ARConfiguration](https://developer.apple.com/documentation/arkit/arconfiguration/configurablecapturedeviceforprimarycamera), not a separate session. [AVCaptureDevice.focusPointOfInterest](https://developer.apple.com/documentation/avfoundation/avcapturedevice/focuspointofinterest) and continuous autofocus must both be supported. The app does not change exposure or request additional permissions.
- Linux/macOS: `swiftc IMUNavigator/Engine/CameraFraming.swift Tests/CameraFramingCheck.swift -o /tmp/framing-test && /tmp/framing-test`. For the serial transaction and cancellation test add `IMUNavigator/Engine/CameraFocusRequest.swift` and replace the test source with `Tests/CameraFocusRequestCheck.swift`.
- Metal-capable Mac: `xcrun swiftc IMUNavigator/Engine/CameraFraming.swift IMUNavigator/Views/CameraPreviewPixels.swift Tests/CameraFramingAppleCheck.swift -o /tmp/camera-pixels && /tmp/camera-pixels`. A simulator UI check is `SliderUITests/SliderUITests/testCameraFocusControlWithoutHardware`. Neither test measures optical sharpness.
- Physical iPhone / iPad: while parked or at a desk, place an asymmetric printed target and a nearby object at different distances. In portrait, landscape-left and landscape-right, compare the chosen screen point and the actual region of sharpest detail. Verify an off-center point and reset through the control, rotation, view removal and background/foreground. If LiDAR is available verify that a region on the right of the camera scene is on the right of the local cloud with its orbit view reset (it is an oblique 3D view, not a pixel-aligned depth overlay). No recording of the monitor, car cabin, licence plates or personal route need be sent. A still screenshot alone cannot establish whether glass rather than the road received optical focus.

A Debug build on a real iOS device can additionally be launched with `--verify-camera-frame-geometry`: in the camera tab of a normally authorized session, the first fresh frame with normal tracking compares real `ARFrame.displayTransform` and camera intrinsics against `ARCamera.projectPoint` for both landscape orientations and both portrait orientations, for three off-center picks and two local point-cloud axes. Only a pass line (or failed check) is produced. This check does not itself start a session or save frames; it is absent from Release. Actual lens sharpness still needs a physical target.

## Metal row-order regression

A Metal drawable stores visible rows from the top, while `CameraFraming.ciPixels` intentionally produces logical Core Image coordinates from the bottom. The renderer sets [`CIRenderDestination.isFlipped`](https://developer.apple.com/documentation/coreimage/cirenderdestination/isflipped) explicitly on the caller’s command buffer; no focus or depth coordinates are reversed. The Mac test now isolates the CVPixelBuffer source with four 1×1 reads, checks the destination alone using red/green logical CI bands, and compares raw Metal rows and focus picks at all four corners in six layouts. A missing Metal device, encoding error or wrong corner remains a failure.


The focus selector and its native status are siblings of the Metal preview, not
children of its drawable surface. Foreground interruptions pause the renderer
without removing the camera controls; a covered screen or a background scene
still tears down the stage. Focus requests continue to use only a fresh
presented frame and the authorized AR capture device. The simulator UI gate
checks that the camera segment is selected, that the control is hittable,
that an ordinary tap does not send a request, and that an armed tap without
hardware shows an unavailable notice (never a successful focus). An actual
device is still required to validate optics and handling on a mounted phone.
