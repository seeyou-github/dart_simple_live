import 'dart:async';
import 'dart:io';
import 'package:auto_orientation_v2/auto_orientation_v2.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:file_picker/file_picker.dart';
import 'package:floating/floating.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:image_gallery_saver_plus/image_gallery_saver_plus.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:canvas_danmaku/canvas_danmaku.dart';
import 'package:volume_controller/volume_controller.dart';
import 'package:screen_brightness/screen_brightness.dart';
import 'package:simple_live_app/app/app_dirs.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/app/controller/base_controller.dart';
import 'package:simple_live_app/app/custom_throttle.dart';
import 'package:simple_live_app/app/log.dart';
import 'package:simple_live_app/app/utils.dart';
import 'package:simple_live_app/services/audio_mode/audio_notification.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:window_manager/window_manager.dart';

mixin PlayerMixin {
  GlobalKey<VideoState> globalPlayerKey = GlobalKey<VideoState>();
  GlobalKey globalDanmuKey = GlobalKey();

  /// 播放器实例
  late final player = Player(
    configuration: PlayerConfiguration(
      title: "Live Player",
      logLevel: AppSettingsController.instance.logEnable.value
          ? MPVLogLevel.info
          : MPVLogLevel.error,
    ),
  );

  /// 初始化播放器并设置 ao 参数
  Future<void> initializePlayer() async {
    var pp = player.platform as NativePlayer;
    // 设置音频输出驱动
    if (AppSettingsController.instance.customPlayerOutput.value) {
      if (player.platform is NativePlayer) {
        await (player.platform as dynamic).setProperty(
          'ao',
          AppSettingsController.instance.audioOutputDriver.value,
        );
      }
    }
    // media_kit 仓库更新导致的问题，临时解决办法
    if (Platform.isAndroid) {
      await pp.setProperty('force-seekable', 'yes');
    }
  }

  /// 视频控制器
  late final videoController = VideoController(
    player,
    configuration: AppSettingsController.instance.customPlayerOutput.value
        ? VideoControllerConfiguration(
            vo: AppSettingsController.instance.videoOutputDriver.value,
            hwdec: AppSettingsController.instance.videoHardwareDecoder.value,
          )
        : AppSettingsController.instance.playerCompatMode.value
            ? const VideoControllerConfiguration(
                vo: 'mediacodec_embed',
                hwdec: 'mediacodec',
              )
            : VideoControllerConfiguration(
                enableHardwareAcceleration:
                    AppSettingsController.instance.hardwareDecode.value,
                androidAttachSurfaceAfterVideoParameters: false,
              ),
  );
}

mixin PlayerStateMixin on PlayerMixin {
  ///音量控制条计时器
  Timer? hidevolumeTimer;

  /// 是否进入桌面端小窗
  RxBool smallWindowState = false.obs;

  /// 是否显示弹幕（运行时临时开关，全局共享）
  ///
  /// 委托到 AppSettingsController.danmuRuntimeEnable：
  /// 不持久化、不写入「默认开关」，退出播放页仍有效，关闭软件失效，
  /// 每次启动软件以「默认开关」为初始状态。
  RxBool get showDanmakuState =>
      AppSettingsController.instance.danmuRuntimeEnable;

  /// 切换弹幕显示（运行时临时开关）
  void toggleDanmaku() {
    var settings = AppSettingsController.instance;
    settings.danmuRuntimeEnable.value = !settings.danmuRuntimeEnable.value;
  }

  /// 是否显示控制器
  RxBool showControlsState = false.obs;

  /// 移动端全屏且弹幕关闭时，悬浮聊天是否显示
  RxBool floatingChatVisible = false.obs;

  /// 悬浮聊天的 30 秒无新消息隐藏计时器
  Timer? floatingChatHideTimer;

  /// 竖屏直播是否已自动进入过全屏（每次进入播放页只自动进入一次）
  bool autoFullScreenForVerticalDone = false;

  /// 是否显示设置窗口
  RxBool showSettingState = false.obs;

  /// 是否显示弹幕设置窗口
  RxBool showDanmakuSettingState = false.obs;

  /// 是否处于锁定控制器状态
  RxBool lockControlsState = false.obs;

  /// 是否处于全屏状态（桌面端为系统级无边框全屏）
  RxBool fullScreenState = false.obs;

  /// 是否处于窗口全屏（仅视频铺满窗口客户区，不改变系统窗口状态，仅桌面端可用）
  RxBool windowFullScreenState = false.obs;

  /// 是否处于音频模式（关闭视频解码，只播放声音，画面用黑屏替代）
  RxBool audioMode = false.obs;

  /// 音频模式是否由用户手动开启：自动进入的会在回到前台 / 窗口重新获得焦点时退出
  bool audioModeManual = false;

  /// 桌面端音频模式下替代黑屏的「最后一帧画面」
  ///
  /// 进入音频模式前（mpv `vid=no` 之前）抓一张当前画面，窗口最小化 / 失焦后
  /// 仍显示这张静帧，不再整块黑屏。
  final Rxn<Uint8List> frozenFrame = Rxn<Uint8List>();

  /// 退出音频模式后延迟释放静帧的定时器：
  /// 视频轨道刚恢复解码时还没有新帧，立刻撤掉静帧会闪一下黑屏
  Timer? _frozenFrameTimer;

  /// 抓帧重入保护（后台监控可能重复触发进入音频模式）
  bool _capturingFrozenFrame = false;

  /// 是否应显示全屏播放器 UI（系统全屏 或 窗口全屏）
  bool get isFullScreenUI =>
      fullScreenState.value || windowFullScreenState.value;

  /// 切换窗口全屏（视频铺满窗口，不改变系统窗口状态）
  void toggleWindowFullScreen() {
    if (Platform.isAndroid || Platform.isIOS) {
      return;
    }
    if (windowFullScreenState.value) {
      exitWindowFullScreen();
    } else {
      enterWindowFullScreen();
    }
  }

  /// 进入窗口全屏：复用全屏 UI，但不调用系统级全屏接口
  void enterWindowFullScreen() {
    if (Platform.isAndroid || Platform.isIOS || smallWindowState.value) {
      return;
    }
    fullScreenState.value = false;
    windowFullScreenState.value = true;
    showControls();
  }

  /// 退出窗口全屏
  void exitWindowFullScreen() {
    windowFullScreenState.value = false;
  }

  /// 显示手势Tip
  RxBool showGestureTip = false.obs;

  /// 手势Tip文本
  RxString gestureTipText = "".obs;

  /// 显示提示底部Tip
  RxBool showBottomTip = false.obs;

  /// 提示底部Tip文本
  RxString bottomTipText = "".obs;

  /// 自动隐藏控制器计时器
  Timer? hideControlsTimer;

  /// 自动隐藏提示计时器
  Timer? hideSeekTipTimer;

  /// 是否为竖屏直播间
  var isVertical = false.obs;

  Widget? danmakuView;

  var showQualites = false.obs;
  var showLines = false.obs;

  /// 隐藏控制器
  void hideControls() {
    showControlsState.value = false;
    hideControlsTimer?.cancel();
  }

  void setLockState() {
    lockControlsState.value = !lockControlsState.value;
    if (lockControlsState.value) {
      showControlsState.value = false;
    } else {
      showControlsState.value = true;
    }
  }

  /// 显示控制器
  void showControls() {
    showControlsState.value = true;
    resetHideControlsTimer();
  }

  /// 开始隐藏控制器计时
  /// - 当点击控制器上时功能时需要重新计时
  void resetHideControlsTimer() {
    hideControlsTimer?.cancel();

    hideControlsTimer = Timer(const Duration(seconds: 5), hideControls);
  }

  /// 是否可以显示悬浮聊天：仅移动端竖屏直播全屏、弹幕关闭、非音频模式时
  bool get canShowFloatingChat =>
      (Platform.isAndroid || Platform.isIOS) &&
      isVertical.value &&
      fullScreenState.value &&
      !windowFullScreenState.value &&
      !smallWindowState.value &&
      !audioMode.value &&
      !showDanmakuState.value;

  void hideFloatingChat() {
    floatingChatVisible.value = false;
    floatingChatHideTimer?.cancel();
    floatingChatHideTimer = null;
  }

  void resetFloatingChatHideTimer() {
    floatingChatHideTimer?.cancel();
    floatingChatHideTimer =
        Timer(const Duration(seconds: 30), hideFloatingChat);
  }

  /// 收到新聊天消息：移动端全屏且弹幕关闭时显示悬浮聊天并重新计时
  void onChatMessageReceived() {
    if (!canShowFloatingChat) {
      return;
    }
    floatingChatVisible.value = true;
    resetFloatingChatHideTimer();
  }

  /// 点击下半区域显示/隐藏悬浮聊天
  void toggleFloatingChat() {
    if (!canShowFloatingChat) {
      return;
    }
    if (floatingChatVisible.value) {
      hideFloatingChat();
    } else {
      floatingChatVisible.value = true;
      resetFloatingChatHideTimer();
    }
  }

  void updateScaleMode() {
    var boxFit = BoxFit.contain;
    double? aspectRatio;
    if (player.state.width != null && player.state.height != null) {
      aspectRatio = player.state.width! / player.state.height!;
    }

    if (AppSettingsController.instance.scaleMode.value == 0) {
      boxFit = BoxFit.contain;
    } else if (AppSettingsController.instance.scaleMode.value == 1) {
      boxFit = BoxFit.fill;
    } else if (AppSettingsController.instance.scaleMode.value == 2) {
      boxFit = BoxFit.cover;
    } else if (AppSettingsController.instance.scaleMode.value == 3) {
      boxFit = BoxFit.contain;
      aspectRatio = 16 / 9;
    } else if (AppSettingsController.instance.scaleMode.value == 4) {
      boxFit = BoxFit.contain;
      aspectRatio = 4 / 3;
    }
    globalPlayerKey.currentState?.update(aspectRatio: aspectRatio, fit: boxFit);
  }
}
mixin PlayerDanmakuMixin on PlayerStateMixin {
  /// 弹幕控制器
  DanmakuController? danmakuController;

  void initDanmakuController(DanmakuController e) {
    danmakuController = e;
    // danmakuController?.updateOption(
    //   DanmakuOption(
    //     fontSize: AppSettingsController.instance.danmuSize.value,
    //     area: AppSettingsController.instance.danmuArea.value,
    //     duration: AppSettingsController.instance.danmuSpeed.value,
    //     opacity: AppSettingsController.instance.danmuOpacity.value,
    //     strokeWidth: AppSettingsController.instance.danmuStrokeWidth.value,
    //     fontWeight: FontWeight
    //         .values[AppSettingsController.instance.danmuFontWeight.value],
    //   ),
    // );
  }

  void updateDanmuOption(DanmakuOption? option) {
    if (danmakuController == null || option == null) return;
    danmakuController!.updateOption(option);
  }

  void disposeDanmakuController() {
    danmakuController?.clear();
  }

  void addDanmaku(List<DanmakuContentItem> items) {
    // 音频模式下不刷新弹幕，省掉画布重绘
    if (audioMode.value) {
      return;
    }
    if (!showDanmakuState.value) {
      return;
    }
    for (var item in items) {
      danmakuController?.addDanmaku(item);
    }
  }
}
mixin PlayerSystemMixin on PlayerMixin, PlayerStateMixin, PlayerDanmakuMixin {
  final DeviceInfoPlugin deviceInfo = DeviceInfoPlugin();

  final pip = Floating();
  StreamSubscription<PiPStatus>? _pipSubscription;

  //final VolumeController volumeController = VolumeController();

  /// 检测到竖屏直播时自动进入全屏（移动端）
  void checkAutoFullScreenForVerticalVideo() {
    if (autoFullScreenForVerticalDone ||
        !(Platform.isAndroid || Platform.isIOS)) {
      return;
    }
    final width = player.state.width;
    final height = player.state.height;
    if (width == null || height == null || width <= 0 || height <= 0) {
      return;
    }
    if (height > width) {
      autoFullScreenForVerticalDone = true;
      if (!fullScreenState.value) {
        enterFullScreen();
      }
    }
  }

  /// 初始化一些系统状态
  void initSystem() async {
    if (Platform.isAndroid || Platform.isIOS) {
      VolumeController.instance.showSystemUI = false;
    }

    // 屏幕常亮
    //WakelockPlus.enable();

    // 开始隐藏计时
    resetHideControlsTimer();

    // 进入全屏模式
    if (AppSettingsController.instance.autoFullScreen.value) {
      enterFullScreen();
    }
  }

  /// 释放一些系统状态
  Future resetSystem() async {
    _pipSubscription?.cancel();
    //pip.dispose();
    await SystemChrome.setEnabledSystemUIMode(
      SystemUiMode.edgeToEdge,
      overlays: SystemUiOverlay.values,
    );

    await setPortraitOrientation();
    if (Platform.isAndroid || Platform.isIOS || Platform.isMacOS) {
      // 亮度重置,桌面平台可能会报错,暂时不处理桌面平台的亮度
      try {
        await ScreenBrightness.instance.resetApplicationScreenBrightness();
      } catch (e) {
        Log.logPrint(e);
      }
    }

    await WakelockPlus.disable();
  }

  /// 音频模式通知栏使用的直播间信息，由 LiveRoomController 覆盖
  ({String id, String title, String artist, String avatar})?
      get audioNotificationInfo => null;

  /// 进入音频模式：关闭视频解码、停止弹幕刷新，移动端显示常驻通知
  ///
  /// [manual] 为用户手动开启：回到前台 / 窗口重新获得焦点时不会自动退出。
  ///
  /// 「设置 - 直播间设置 - 进入后台自动暂停」只对移动端生效：移动端进入后台
  /// 等于离开 App，开启该开关时应保持暂停，不自动进入音频模式；桌面端最小化 /
  /// 失焦本来就是「只听声音」的使用场景，不受该开关限制。
  Future<void> enterAudioMode({bool manual = false}) async {
    // 自动进入路径统一拦截（仅移动端）：后台自动暂停开启时不进入音频模式
    if (!manual &&
        (Platform.isAndroid || Platform.isIOS) &&
        AppSettingsController.instance.playerAutoPause.value) {
      Log.d("已开启「进入后台自动暂停」，跳过自动进入音频模式");
      return;
    }
    audioModeManual = audioModeManual || manual;
    if (audioMode.value) {
      return;
    }
    // 抓帧必须在关闭视频解码之前：之后再截就只有黑屏了（仅桌面端）
    _frozenFrameTimer?.cancel();
    _frozenFrameTimer = null;
    await captureFrozenFrame();
    audioMode.value = true;
    hideFloatingChat();
    danmakuController?.clear();
    // 只听声音，屏幕不需要常亮（失败不影响音频模式生效）
    try {
      await WakelockPlus.disable();
    } catch (e) {
      Log.logPrint(e);
    }
    await setVideoTrackEnabled(false);
    await startAudioNotification();
  }

  /// 退出音频模式：恢复视频解码
  Future<void> exitAudioMode({bool manual = false}) async {
    if (manual) {
      audioModeManual = false;
    }
    if (!audioMode.value) {
      await stopAudioNotification();
      return;
    }
    audioMode.value = false;
    audioModeManual = false;
    await setVideoTrackEnabled(true);
    if (player.state.playing) {
      await WakelockPlus.enable();
    }
    await stopAudioNotification();
    // 视频重新解码需要一点时间出新帧：先保留静帧，稍后再释放，
    // 避免恢复瞬间闪一下黑屏
    _releaseFrozenFrame();
  }

  /// 抓取当前画面作为音频模式的静帧（仅桌面端，失败静默）
  ///
  /// 带超时兜底：截图内部会等待视频输出就绪，某些流可能长时间不返回，
  /// 不能因此卡住「进入音频模式」。
  Future<void> captureFrozenFrame() async {
    if (Platform.isAndroid || Platform.isIOS || _capturingFrozenFrame) {
      return;
    }
    _capturingFrozenFrame = true;
    try {
      var bytes = await player
          .screenshot(format: 'image/jpeg')
          .timeout(const Duration(seconds: 1));
      if (bytes != null && bytes.isNotEmpty) {
        frozenFrame.value = bytes;
        // 抓帧期间若已退出音频模式（例如窗口状态切换导致快速进出音频模式），
        // 此时没有人再释放静帧，会一直盖在视频上，必须在这里补一次释放。
        if (!audioMode.value) {
          _releaseFrozenFrame();
        }
      }
    } catch (e) {
      // 未出帧 / 已关闭 / 超时：保持黑屏兜底即可
      Log.logPrint(e);
    } finally {
      _capturingFrozenFrame = false;
    }
  }

  /// 延迟释放静帧：等视频恢复出帧后再撤掉
  void _releaseFrozenFrame() {
    _frozenFrameTimer?.cancel();
    // 不能因为当前静帧为空就提前返回：抓帧是异步的，可能在本方法调用之后
    // 才写入 frozenFrame，那样静帧就永远不会被释放。
    _frozenFrameTimer = Timer(const Duration(milliseconds: 800), () {
      _frozenFrameTimer = null;
      if (!audioMode.value) {
        frozenFrame.value = null;
      }
    });
  }

  /// 音频模式开关（移动端控制条按钮）
  Future<void> toggleAudioMode() async {
    if (audioMode.value) {
      await exitAudioMode(manual: true);
      SmartDialog.showToast("已退出音频模式");
    } else {
      await enterAudioMode(manual: true);
      SmartDialog.showToast("已进入音频模式，仅播放声音");
    }
  }

  /// 开关视频解码轨道：关闭后不再解码、不再产生画面，CPU / GPU 占用大幅下降
  Future<void> setVideoTrackEnabled(bool enabled) async {
    try {
      if (player.platform is NativePlayer) {
        await (player.platform as NativePlayer)
            .setProperty('vid', enabled ? 'auto' : 'no');
      }
    } catch (e) {
      Log.logPrint(e);
    }
  }

  /// 桌面端：窗口最小化或失去焦点后的音频模式调度
  /// 已移至 LiveRoomController.scheduleAutoAudioMode()：
  /// 立即进入 + 每秒后台监控自愈（误派发事件可能撤销单次进入，需兜底）。

  /// 开启后台音频通知（仅 Android）
  Future<void> startAudioNotification() async {
    if (!AudioNotification.supported) {
      return;
    }
    var info = audioNotificationInfo;
    if (info == null) {
      return;
    }
    // 通知栏按钮与播放器状态联动
    AudioNotification.onTogglePlay = () async {
      if (player.state.playing) {
        await player.pause();
      } else {
        await player.play();
      }
    };
    await AudioNotification.instance.show(
      title: info.title,
      artist: info.artist,
      avatar: info.avatar,
      playing: player.state.playing,
    );
  }

  /// 关闭后台音频通知
  Future<void> stopAudioNotification() async {
    // 清掉回调，避免静态引用一直持有已关闭的播放器
    AudioNotification.onTogglePlay = null;
    await AudioNotification.instance.hide();
  }

  /// 进入全屏
  void enterFullScreen() {
    windowFullScreenState.value = false;
    fullScreenState.value = true;
    if (Platform.isAndroid || Platform.isIOS) {
      //全屏
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual, overlays: []);
      if (!isVertical.value) {
        //横屏
        setLandscapeOrientation();
      }
    } else {
      windowManager.setFullScreen(true);
    }
    if (Platform.isAndroid || Platform.isIOS) {
      onChatMessageReceived();
    }
    //danmakuController?.clear();
  }

  /// 退出全屏
  void exitFull() {
    hideFloatingChat();
    if (Platform.isAndroid || Platform.isIOS) {
      SystemChrome.setEnabledSystemUIMode(
        SystemUiMode.edgeToEdge,
        overlays: SystemUiOverlay.values,
      );
      setPortraitOrientation();
    } else {
      windowManager.setFullScreen(false);
    }
    fullScreenState.value = false;

    //danmakuController?.clear();
  }

  Size? _lastWindowSize;
  Offset? _lastWindowPosition;

  ///小窗模式()
  void enterSmallWindow() async {
    if (!(Platform.isAndroid || Platform.isIOS)) {
      windowFullScreenState.value = false;
      fullScreenState.value = true;
      smallWindowState.value = true;

      // 读取窗口大小
      _lastWindowSize = await windowManager.getSize();
      _lastWindowPosition = await windowManager.getPosition();

      windowManager.setTitleBarStyle(TitleBarStyle.hidden);
      // 获取视频窗口大小
      var width = player.state.width ?? 16;
      var height = player.state.height ?? 9;

      // 横屏还是竖屏
      if (height > width) {
        var aspectRatio = width / height;
        windowManager.setSize(Size(400, 400 / aspectRatio));
      } else {
        var aspectRatio = height / width;
        windowManager.setSize(Size(280 / aspectRatio, 280));
      }

      windowManager.setAlwaysOnTop(true);
    }
  }

  ///退出小窗模式()
  void exitSmallWindow() {
    if (!(Platform.isAndroid || Platform.isIOS)) {
      fullScreenState.value = false;
      smallWindowState.value = false;
      windowManager.setTitleBarStyle(TitleBarStyle.normal);
      windowManager.setSize(_lastWindowSize!);
      windowManager.setPosition(_lastWindowPosition!);
      windowManager.setAlwaysOnTop(false);
      //windowManager.setAlignment(Alignment.center);
    }
  }

  /// 设置横屏
  Future setLandscapeOrientation() async {
    if (await beforeIOS16()) {
      AutoOrientation.landscapeAutoMode();
    } else {
      SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    }
  }

  /// 设置竖屏
  Future setPortraitOrientation() async {
    if (await beforeIOS16()) {
      AutoOrientation.portraitAutoMode();
    } else {
      await SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    }
  }

  /// 是否是IOS16以下
  Future<bool> beforeIOS16() async {
    if (Platform.isIOS) {
      var info = await deviceInfo.iosInfo;
      var version = info.systemVersion;
      var versionInt = int.tryParse(version.split('.').first) ?? 0;
      return versionInt < 16;
    } else {
      return false;
    }
  }

  Future saveScreenshot() async {
    try {
      SmartDialog.showLoading(msg: "正在保存截图");
      //检查相册权限,仅iOS需要
      var permission = await Utils.checkPhotoPermission();
      if (!permission) {
        SmartDialog.showToast("没有相册权限");
        SmartDialog.dismiss(status: SmartStatus.loading);
        return;
      }

      var imageData = await player.screenshot();
      if (imageData == null) {
        SmartDialog.showToast("截图失败,数据为空");
        SmartDialog.dismiss(status: SmartStatus.loading);
        return;
      }

      if (Platform.isIOS || Platform.isAndroid) {
        await ImageGallerySaverPlus.saveImage(imageData);
        SmartDialog.showToast("已保存截图至相册");
      } else if (Platform.isWindows) {
        var dir = await AppDirs.appDataSubdirectory('screenshots');
        var file = File(
          '${dir.path}${Platform.pathSeparator}${DateTime.now().millisecondsSinceEpoch}.jpg',
        );
        await file.writeAsBytes(imageData);
        SmartDialog.showToast("已保存截图至${file.path}");
      } else {
        //选择保存文件夹
        var path = await FilePicker.platform.saveFile(
          allowedExtensions: ["jpg"],
          type: FileType.image,
          fileName: "${DateTime.now().millisecondsSinceEpoch}.jpg",
        );
        if (path == null) {
          SmartDialog.showToast("取消保存");
          SmartDialog.dismiss(status: SmartStatus.loading);
          return;
        }
        var file = File(path);
        await file.writeAsBytes(imageData);
        SmartDialog.showToast("已保存截图至${file.path}");
      }
    } catch (e) {
      Log.logPrint(e);
      SmartDialog.showToast("截图失败");
    } finally {
      SmartDialog.dismiss(status: SmartStatus.loading);
    }
  }

  /// 开启小窗播放前弹幕状态
  bool danmakuStateBeforePIP = false;

  Future enablePIP() async {
    if (!Platform.isAndroid) {
      return;
    }
    if (await pip.isPipAvailable == false) {
      SmartDialog.showToast("设备不支持小窗播放");
      return;
    }
    danmakuStateBeforePIP = showDanmakuState.value;
    //关闭并清除弹幕
    if (AppSettingsController.instance.pipHideDanmu.value &&
        danmakuStateBeforePIP) {
      showDanmakuState.value = false;
    }
    danmakuController?.clear();
    //关闭控制器
    showControlsState.value = false;

    //监听事件
    var width = player.state.width ?? 0;
    var height = player.state.height ?? 0;
    Rational ratio = const Rational.landscape();
    if (height > width) {
      ratio = const Rational.vertical();
    } else {
      ratio = const Rational.landscape();
    }
    await pip.enable(ImmediatePiP(aspectRatio: ratio));

    _pipSubscription ??= pip.pipStatusStream.listen((event) {
      if (event == PiPStatus.disabled) {
        danmakuController?.clear();
        showDanmakuState.value = danmakuStateBeforePIP;
      }
      Log.w(event.toString());
    });
  }
}
mixin PlayerGestureControlMixin
    on PlayerStateMixin, PlayerMixin, PlayerSystemMixin {
  /// 单击显示/隐藏控制器
  void onTap() {
    if (showControlsState.value) {
      hideControls();
    } else {
      showControls();
    }
  }

  //桌面端操控
  void onEnter(PointerEnterEvent event) {
    if (!showControlsState.value) {
      showControls();
    }
  }

  void onExit(PointerExitEvent event) {
    if (showControlsState.value) {
      hideControls();
    }
  }

  /// 桌面端鼠标在播放器区域（含控件栏区域）移动时显示控制器
  ///
  /// 每次移动都重新计时，避免鼠标持续移动时控件栏被自动隐藏；
  /// PointerHoverEvent 只由鼠标/触控笔触发，不影响移动端手势逻辑。
  void onHover(PointerHoverEvent event) {
    showControls();
  }

  /// 双击全屏/退出全屏
  void onDoubleTap(TapDownDetails details) {
    if (lockControlsState.value) {
      return;
    }
    if (windowFullScreenState.value) {
      exitWindowFullScreen();
    } else if (fullScreenState.value) {
      exitFull();
    } else {
      enterFullScreen();
    }
  }

  bool verticalDragging = false;
  bool leftVerticalDrag = false;
  var _currentVolume = 0.0;
  var _currentBrightness = 1.0;
  var verStartPosition = 0.0;

  DelayedThrottle? throttle;

  /// 竖向手势开始
  void onVerticalDragStart(DragStartDetails details) async {
    if (lockControlsState.value && fullScreenState.value) {
      return;
    }
    // 下半区域的拖动交给悬浮聊天列表滚动，不调整亮度/音量
    if (canShowFloatingChat && details.globalPosition.dy >= Get.height * 0.5) {
      return;
    }

    final dy = details.globalPosition.dy;
    // 开始位置必须是中间2/4的位置
    if (dy < Get.height * 0.25 || dy > Get.height * 0.75) {
      return;
    }

    verStartPosition = dy;
    leftVerticalDrag = details.globalPosition.dx < Get.width / 2;

    throttle = DelayedThrottle(200);

    verticalDragging = true;
    if (Platform.isAndroid || Platform.isIOS || Platform.isMacOS) {
      showGestureTip.value = true;
    }
    if (Platform.isAndroid || Platform.isIOS) {
      _currentVolume = await VolumeController.instance.getVolume();
    }
    if (Platform.isAndroid || Platform.isIOS || Platform.isMacOS) {
      _currentBrightness = await ScreenBrightness.instance.application;
    }
  }

  /// 竖向手势更新
  void onVerticalDragUpdate(DragUpdateDetails e) async {
    if (lockControlsState.value && fullScreenState.value) {
      return;
    }
    if (verticalDragging == false) return;
    if (!Platform.isAndroid && !Platform.isIOS) {
      return;
    }
    //String text = "";
    //double value = 0.0;

    Log.logPrint("$verStartPosition/${e.globalPosition.dy}");

    if (leftVerticalDrag) {
      setGestureBrightness(e.globalPosition.dy);
    } else {
      setGestureVolume(e.globalPosition.dy);
    }
  }

  int lastVolume = -1; // it's ok to be -1

  void setGestureVolume(double dy) {
    double value = 0.0;
    double seek;
    if (dy > verStartPosition) {
      value = ((dy - verStartPosition) / (Get.height * 0.5));

      seek = _currentVolume - value;
      if (seek < 0) {
        seek = 0;
      }
    } else {
      value = ((dy - verStartPosition) / (Get.height * 0.5));
      seek = value.abs() + _currentVolume;
      if (seek > 1) {
        seek = 1;
      }
    }
    int volume = _convertVolume((seek * 100).round());
    if (volume == lastVolume) {
      return;
    }
    lastVolume = volume;
    // update UI outside throttle to make it more fluent
    gestureTipText.value = "音量 $volume%";
    throttle?.invoke(() async => await _realSetVolume(volume));
  }

  // 0 to 100, 5 step each
  int _convertVolume(int volume) {
    return (volume / 5).round() * 5;
  }

  Future _realSetVolume(int volume) async {
    Log.logPrint(volume);
    VolumeController.instance.setVolume(volume / 100);
  }

  void setGestureBrightness(double dy) {
    double value = 0.0;
    if (dy > verStartPosition) {
      value = ((dy - verStartPosition) / (Get.height * 0.5));

      var seek = _currentBrightness - value;
      if (seek < 0) {
        seek = 0;
      }
      ScreenBrightness.instance.setApplicationScreenBrightness(seek);

      gestureTipText.value = "亮度 ${(seek * 100).toInt()}%";
      Log.logPrint(value);
    } else {
      value = ((dy - verStartPosition) / (Get.height * 0.5));
      var seek = value.abs() + _currentBrightness;
      if (seek > 1) {
        seek = 1;
      }

      ScreenBrightness.instance.setApplicationScreenBrightness(seek);
      gestureTipText.value = "亮度 ${(seek * 100).toInt()}%";
      Log.logPrint(value);
    }
  }

  /// 竖向手势完成
  void onVerticalDragEnd(DragEndDetails details) async {
    if (lockControlsState.value && fullScreenState.value) {
      return;
    }
    throttle = null;
    verticalDragging = false;
    leftVerticalDrag = false;
    showGestureTip.value = false;
  }
}

class PlayerController extends BaseController
    with
        PlayerMixin,
        PlayerStateMixin,
        PlayerDanmakuMixin,
        PlayerSystemMixin,
        PlayerGestureControlMixin {
  @override
  void onInit() {
    initSystem();
    initStream();
    //设置音量
    player.setVolume(AppSettingsController.instance.playerVolume.value);
    super.onInit();
  }

  StreamSubscription<String>? _errorSubscription;
  StreamSubscription? _completedSubscription;
  StreamSubscription? _widthSubscription;
  StreamSubscription? _heightSubscription;
  StreamSubscription? _logSubscription;
  StreamSubscription? _playingSubscription;

  void initStream() {
    _errorSubscription = player.stream.error.listen((event) {
      Log.d("播放器错误：$event");
      // 跳过无音频输出的错误
      // Could not open/initialize audio device -> no sound.
      if (event.contains('no sound.')) {
        return;
      }
      //SmartDialog.showToast(event);
      mediaError(event);
    });

    _playingSubscription = player.stream.playing.listen((event) {
      if (event) {
        // 音频模式下屏幕无需常亮
        if (!audioMode.value) {
          WakelockPlus.enable();
        }
        Log.d("Playing");
      }
      if (audioMode.value) {
        // 同步通知栏的播放 / 暂停状态
        AudioNotification.instance.setPlaying(event);
      }
    });

    _completedSubscription = player.stream.completed.listen((event) {
      if (event) {
        mediaEnd();
      }
    });
    _logSubscription = player.stream.log.listen((event) {
      Log.d("播放器日志：$event");
    });
    _widthSubscription = player.stream.width.listen((event) {
      Log.d(
        'width:$event  W:${(player.state.width)}  H:${(player.state.height)}',
      );
      isVertical.value =
          (player.state.height ?? 9) > (player.state.width ?? 16);
      checkAutoFullScreenForVerticalVideo();
    });
    _heightSubscription = player.stream.height.listen((event) {
      Log.d(
        'height:$event  W:${(player.state.width)}  H:${(player.state.height)}',
      );
      isVertical.value =
          (player.state.height ?? 9) > (player.state.width ?? 16);
      checkAutoFullScreenForVerticalVideo();
    });
  }

  void disposeStream() {
    _errorSubscription?.cancel();
    _completedSubscription?.cancel();
    _widthSubscription?.cancel();
    _heightSubscription?.cancel();
    _logSubscription?.cancel();
    _pipSubscription?.cancel();
    _playingSubscription?.cancel();
  }

  void mediaEnd() {
    WakelockPlus.disable();
  }

  void mediaError(String error) {
    WakelockPlus.disable();
  }

  void showDebugInfo() {
    Utils.showBottomSheet(
      title: "播放信息",
      child: ListView(
        children: [
          ListTile(
            title: const Text("Resolution"),
            subtitle: Text('${player.state.width}x${player.state.height}'),
            onTap: () {
              Clipboard.setData(
                ClipboardData(
                  text:
                      "Resolution\n${player.state.width}x${player.state.height}",
                ),
              );
            },
          ),
          ListTile(
            title: const Text("VideoParams"),
            subtitle: Text(player.state.videoParams.toString()),
            onTap: () {
              Clipboard.setData(
                ClipboardData(text: "VideoParams\n${player.state.videoParams}"),
              );
            },
          ),
          ListTile(
            title: const Text("AudioParams"),
            subtitle: Text(player.state.audioParams.toString()),
            onTap: () {
              Clipboard.setData(
                ClipboardData(text: "AudioParams\n${player.state.audioParams}"),
              );
            },
          ),
          ListTile(
            title: const Text("Media"),
            subtitle: Text(player.state.playlist.toString()),
            onTap: () {
              Clipboard.setData(
                ClipboardData(text: "Media\n${player.state.playlist}"),
              );
            },
          ),
          ListTile(
            title: const Text("AudioTrack"),
            subtitle: Text(player.state.track.audio.toString()),
            onTap: () {
              Clipboard.setData(
                ClipboardData(text: "AudioTrack\n${player.state.track.audio}"),
              );
            },
          ),
          ListTile(
            title: const Text("VideoTrack"),
            subtitle: Text(player.state.track.video.toString()),
            onTap: () {
              Clipboard.setData(
                ClipboardData(text: "VideoTrack\n${player.state.track.audio}"),
              );
            },
          ),
          ListTile(
            title: const Text("AudioBitrate"),
            subtitle: Text(player.state.audioBitrate.toString()),
            onTap: () {
              Clipboard.setData(
                ClipboardData(
                  text: "AudioBitrate\n${player.state.audioBitrate}",
                ),
              );
            },
          ),
          ListTile(
            title: const Text("Volume"),
            subtitle: Text(player.state.volume.toString()),
            onTap: () {
              Clipboard.setData(
                ClipboardData(text: "Volume\n${player.state.volume}"),
              );
            },
          ),
        ],
      ),
    );
  }

  @override
  void onClose() async {
    Log.w("播放器关闭");
    hideFloatingChat();
    _frozenFrameTimer?.cancel();
    _frozenFrameTimer = null;
    frozenFrame.value = null;
    if (windowFullScreenState.value) {
      exitWindowFullScreen();
    }
    if (smallWindowState.value) {
      exitSmallWindow();
    }
    disposeStream();
    disposeDanmakuController();
    await resetSystem();
    await player.dispose();
    super.onClose();
  }
}
