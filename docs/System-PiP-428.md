# 后台自动画中画 / Automatic system Picture in Picture

这是 428 候选行为，不是已经通过真机验收的发布说明。设置里只有“后台自动画中画”一个开关。开启后，记录行程并在导航页观看实时三维轨迹或相机画面，从该界面返回主屏幕或切到其他 App。普通导航界面本身是媒体源，前台不显示小窗，不需要手动进入播放器。历史行程仍然可以播放和导出有限时长的 MP4。

系统窗口显示本次行程的轨迹、网格、起点/当前位置、已有点云、记录点数、最后观测时间及暂停状态；不把过期位置或缺少的车内配准点云当作实时观测。小窗中保留以前概览的信息；系统控制条、布局和文字尺寸不要求与旧 App 内面板逐像素相同。关闭窗口后不反复弹出；下次回到导航再离开才重新具备触发条件。返回前台后恢复原导航画面。实时活动和经授权的普通后台导航各自独立，不要求画中画运行。

Only real, visible primary navigation video is eligible. A geographic map, a flat plot, history and settings are not inline video players; leaving them does not automatically open a second, hidden player. The native three-dimensional display retains the same scene, camera and gesture controls. Once a real frame is accepted, only one renderer presents the main scene. If Metal/video presentation is unavailable, native display remains in place. The device must support PiP, the app setting must be on, and iOS must permit automatic PiP. The app does not read a private system preference or treat a request, a simulator, or a scene event as proof that a window opened.

We use [AVKit sample-buffer playback](https://developer.apple.com/documentation/avkit/avpictureinpicturecontroller/contentsource-swift.class/init%28samplebufferdisplaylayer%3Aplaybackdelegate%3A%29) and [automatic transition from inline playback](https://developer.apple.com/documentation/avkit/avpictureinpicturecontroller/canstartpictureinpictureautomaticallyfrominline). Apple describes the [video-call content source](https://developer.apple.com/documentation/avkit/adopting-picture-in-picture-for-video-calls) specifically for calls. A navigation session is not a video call. No call, VoIP audio, private background entitlement, extra capture session, or silent media loop is used. PiP does not keep ARKit, LiDAR or ANE alive. An interrupted/paused camera is not a live feed.

## Verification before release

- Portable check: run the Swift lifecycle test; verify no trip, opt-out, other tab, transient inactivity, system decline, real callback, user dismissal and next departure.
- Xcode: compile both iOS targets and run pixel validation plus the foreground-toggle and Home/return UI tests; keep captured AVKit receipts. The Home test records actual capability and actual start count. A simulated background transition is not evidence of an overlay on another app.
- Registered physical iPhone: turn both automatic settings on, record and move in the real camera or orbit view, go Home, visually confirm a single system window with the old overview content. Cross-check timestamps/counts and route-only pauses. Repeat after a window close, an app switch and a system restore. Foreground must never contain a floating miniature.
- Repeat in landscape, lock/unlock, no-camera orbit, tab change, ended trip, app setting off, system setting off, competing media and map/flat mode. Observe accurate decline status and continued independent Live Activity/authorized background recording. Confirm normal camera Tap-to-Focus, heading HUD, orbit pan/zoom/rotation/metrics and memory/energy with and without the feature.
