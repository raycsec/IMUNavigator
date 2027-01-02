# First-frame LiDAR preview (435)

The live depth overlay and mapping have different evidence requirements. The viewport
is prepared as soon as the current foreground AR session supports scene depth and the
user enables its overlay. It no longer waits for the asynchronous depth-coverage sample
used by navigation. It never starts its own camera session or changes camera permissions.

|Input|Display|History/fusion|
|---|---|---|
|First fresh calibrated depth while ARKit is initializing, limited or relocalizing|Current camera frame only; badge “实时单帧 · 不定位”|No previous GPU slices, no recalled cloud, no pose fed back by the renderer|
|Normal pose, non-passenger and not moving rapidly|Registered live view; historical points only with an independently validated origin|Existing recording/quality rules unchanged|
|Vehicle or rapid motion with current depth|Current frame only|Never treat a stationary car interior as evidence of stopped ground motion|
|Missing/incompatible depth or confidence map, missing orientation, ill-formed intrinsics, stale/future sample, paused or hot device|Real reason rather than synthetic points|Nothing new recorded by this preview|

The local preview accepts medium/high confidence depth. Registered rendering still requires
high confidence. In both modes the Metal reconstruction rejects invalid depth, invalid
confidence values, and ranges outside its existing visible interval. ARKit is not required
to deliver a depth map on its first frame: the guarantee is *no deliberate wait for normal
world tracking after the first usable measurement*, not an unconditional frame-rate promise.
The lens axes and the Metal presentation path use device orientation, not an invented world pose.

### 真机验收（公开原生 API，无需导出相机画面）

1. 在具备后置 LiDAR 的受支持 iPhone 上，授予相机权限，启用深度叠层。冷启动相机行程，先让镜头朝可测但纹理较少的近处表面。在 AR 仍处于初始化时，若已得到有效的中/高置信深度，应出现“实时单帧 · 不定位”，而非“等待稳定追踪”。
2. 缓慢对准有纹理的固定物体，观察正常配准后切换为实时/记忆显示。故意切到无法稳定跟踪的区域时只显示当前可用深度；不能把旧场景错叠到新的局部画面。
3. 移开镜头或关闭相机权限，确认不会持续把旧点当作实时输入。检查退出、前后台往返和旋转设备时的状态；不要因模拟器能显示夹具就记为真 LiDAR 通过。

Reference: [Apple ARFrame.sceneDepth](https://developer.apple.com/documentation/arkit/arframe/scenedepth),
[ARCamera.TrackingState.limited](https://developer.apple.com/documentation/arkit/arcamera/trackingstate-swift.enum/limited(_:)).
