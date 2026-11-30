import 'dart:async';
import 'dart:io';
import 'package:auto_orientation_v2/auto_orientation_v2.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:file_picker/file_picker.dart';
import 'package:floating/floating.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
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
    // 关闭弹幕后悬浮聊天重新挂载（正序列表从顶部开始），需对齐到最新消息
    if (canShowFloatingChat) {
      floatingChatDisableAutoScroll.value = false;
      scheduleFloatingChatScrollToLatest();
    }
  }

  /// 是否显示控制器
  RxBool showControlsState = false.obs;

  /// 渲染环境快照计时器（全屏播放期间周期打点）
  Timer? _stateSnapshotTimer;

  /// 渲染环境快照：主题背景色 / 布局尺寸 / 真实窗口状态
  ///
  /// 光看播放器状态判断不了"白底从哪来"：`Scaffold` 的背景色跟着主题走
  /// （亮色主题是纯白），Flutter 布局尺寸和真实窗口尺寸不一致时还会露出一块
  /// 没被绘制的客户区。这两样都必须留证据，否则只能靠猜。
  void logRenderEnvironment(String action) {
    if (Platform.isAndroid || Platform.isIOS) {
      return;
    }
    String theme;
    String mediaQuery;
    try {
      final context = Get.context;
      if (context == null) {
        theme = "context=null";
        mediaQuery = "context=null";
      } else {
        final data = MediaQuery.of(context);
        final t = Theme.of(context);
        theme = "brightness=${t.brightness.name} "
            "scaffold=${t.scaffoldBackgroundColor} "
            "canvas=${t.canvasColor} card=${t.cardColor} "
            "themeMode=${AppSettingsController.instance.themeMode.value}";
        mediaQuery = "mq=${data.size.width.toInt()}x${data.size.height.toInt()} "
            "dpr=${data.devicePixelRatio.toStringAsFixed(2)} "
            "pad=${data.padding} viewPad=${data.viewPadding}";
      }
    } catch (e) {
      theme = "theme(读取失败:$e)";
      mediaQuery = "";
    }
    pLog("$action(渲染环境)", "$theme $mediaQuery $playerStateSnapshot");
    logWindowSnapshot(action);
  }

  /// 真实窗口状态快照（异步接口，单独打一行）
  Future<void> logWindowSnapshot(String action) async {
    try {
      final results = await Future.wait([
        windowManager.isFullScreen(),
        windowManager.isMaximized(),
        windowManager.isMinimized(),
        windowManager.isFocused(),
        windowManager.getSize(),
        windowManager.getPosition(),
      ]);
      pLog(
        "$action(真实窗口)",
        "fullScreen=${results[0]} max=${results[1]} min=${results[2]} "
            "focused=${results[3]} size=${results[4]} pos=${results[5]} "
            "winFull=${windowFullScreenState.value} "
            "small=${smallWindowState.value}",
      );
    } catch (e) {
      pLog("$action(真实窗口读取失败)", "$e");
    }
  }

  /// 开始周期打点（全屏播放期间每 5 秒一次，便于把白屏时刻和状态对上）
  void startStateSnapshot() {
    if (Platform.isAndroid || Platform.isIOS) {
      return;
    }
    if (_stateSnapshotTimer != null) {
      return;
    }
    _stateSnapshotTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      logRenderEnvironment("周期快照");
    });
  }

  void stopStateSnapshot() {
    _stateSnapshotTimer?.cancel();
    _stateSnapshotTimer = null;
  }

  /// 播放器布局尺寸的上一帧记录（变化时打点用）
  double? loggedPlayerWidth;
  double? loggedPlayerHeight;

  /// 音量按钮的 GlobalKey
  ///
  /// 必须由 controller 持有：过去它是 build 方法里的局部变量
  /// （`var volumeButtonkey = GlobalKey();`），每次 build 都会生成一个新的
  /// GlobalKey 挂到同一个 IconButton 上，Flutter 只能把旧 element 卸载、
  /// 重新 inflate 整个按钮。控件栏一显示/隐藏就重建一次，按钮的点击
  /// （以及依赖它的下拉定位）就偶尔失效。
  final GlobalKey volumeButtonKey = GlobalKey();

  /// 移动端全屏且弹幕关闭时，悬浮聊天是否显示
  RxBool floatingChatVisible = false.obs;

  /// 悬浮聊天的 30 秒无新消息隐藏计时器
  Timer? floatingChatHideTimer;

  /// 悬浮聊天列表滚动控制
  final ScrollController floatingChatScrollController = ScrollController();

  /// 用户是否已向上滚动查看历史：为 true 时新消息不打断阅读位置
  var floatingChatDisableAutoScroll = false.obs;

  /// 距列表底部多少像素内仍算「在跟随最新消息」
  static const double _floatingChatFollowTolerance = 24;

  /// 悬浮聊天滚动监听：离开最新端暂停跟随，回到最新端恢复跟随。
  /// 列表已改为正序（最新消息在最底部），因此按「距底部距离」判断，
  /// 上滚看历史时 pixels 变小、距底部变大，不会被误判成在跟随。
  void onFloatingChatScroll() {
    if (!floatingChatScrollController.hasClients) return;
    final position = floatingChatScrollController.position;
    final reading = position.maxScrollExtent - position.pixels >
        _floatingChatFollowTolerance;
    if (reading == floatingChatDisableAutoScroll.value) return;
    floatingChatDisableAutoScroll.value = reading;
    if (reading) {
      // 翻看历史时不自动收起，避免列表在用户眼前消失、阅读位置也一并丢失
      floatingChatHideTimer?.cancel();
      floatingChatHideTimer = null;
    } else {
      resetFloatingChatHideTimer();
    }
  }

  /// 悬浮聊天滚动到最新消息（正序列表的最底部）
  void floatingChatScrollToLatest({bool force = false}) {
    if (!force && floatingChatDisableAutoScroll.value) return;
    if (!floatingChatScrollController.hasClients) return;
    final position = floatingChatScrollController.position;
    if (position.maxScrollExtent - position.pixels <= 0.5) return;
    position.jumpTo(position.maxScrollExtent);
  }

  /// 悬浮聊天是否已安排「滚动到最新」的下一帧任务
  bool _floatingChatScrollTaskPending = false;

  /// 等这一帧布局完成后再滚到最新：新消息的高度只有布局后才是准确的。
  /// 懒加载列表的总高度是估算值，一次 jump 常停在最后几条之前，
  /// 因此连续几帧校正，直到真正贴底（最多 3 帧）。
  void scheduleFloatingChatScrollToLatest({int attempts = 3}) {
    if (_floatingChatScrollTaskPending) return;
    _floatingChatScrollTaskPending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _floatingChatScrollTaskPending = false;
      // 用户中途上滚查看历史时不再追赶
      if (floatingChatDisableAutoScroll.value) return;
      floatingChatScrollToLatest();
      if (attempts <= 1) return;
      // 估算的总高度会在下一帧被修正，继续校正到真正贴底
      scheduleFloatingChatScrollToLatest(attempts: attempts - 1);
    });
  }

  /// 点击向下箭头：恢复跟随并滚动到最新消息
  void resumeFloatingChatAutoScroll() {
    floatingChatDisableAutoScroll.value = false;
    floatingChatScrollToLatest(force: true);
    // 若还有消息未完成布局，下一帧再对齐一次（已到底部时是空操作）
    scheduleFloatingChatScrollToLatest();
  }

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

  /// 静帧允许显示的截止时间：退出音频模式后短时间内仍保留静帧遮住黑屏，
  /// 超过该时间（或看门狗触发）一律不再绘制，避免脏帧永久盖住实时画面
  DateTime? _frozenFrameHoldUntil;

  /// 静帧是否应该绘制到界面上
  bool get frozenFrameVisible =>
      frozenFrame.value != null &&
      (audioMode.value ||
          (_frozenFrameHoldUntil?.isAfter(DateTime.now()) ?? false));

  /// 抓帧重入保护（后台监控可能重复触发进入音频模式）
  bool _capturingFrozenFrame = false;

  /// 非音频模式下仍在绘制静帧的日志限流计数（白层问题排查用）
  int _staleFrameLogCount = 0;

  /// 播放器排障日志：统一 `[P]` 前缀，方便在日志文件里过滤
  ///
  /// 仅在「设置 - 其他 - 日志记录」开启（或 debug 构建）时写文件，
  /// 避免正式包产生大量无意义日志。
  void pLog(String action, [String? detail]) {
    if (kReleaseMode && !AppSettingsController.instance.logEnable.value) {
      return;
    }
    Log.d("[P] $action${detail == null ? '' : ' | $detail'}");
  }

  /// 非音频模式下仍在绘制静帧：说明静帧没有被释放（白层嫌疑），限流记日志
  void noteStaleFramePainted() {
    if (_staleFrameLogCount >= 3) {
      return;
    }
    _staleFrameLogCount++;
    // 该方法在 build 期间被调用，日志会写入 RxList，必须延后到当帧结束再记录
    WidgetsBinding.instance.addPostFrameCallback((_) {
      pLog("静帧在非音频模式下仍被绘制(白层嫌疑)");
    });
  }

  /// 是否应显示全屏播放器 UI（系统全屏 或 窗口全屏）
  bool get isFullScreenUI =>
      fullScreenState.value || windowFullScreenState.value;

  /// 视频解码轨道是否开启（音频模式下 mpv 会被设为 vid=no）
  bool videoTrackEnabledState = true;

  /// 音频模式是否保留视频轨道（桌面端 = 保留）
  ///
  /// 桌面端曾经在进入音频模式时把 mpv 设成 `vid=no`、退出时再设回 `vid=auto`，
  /// 并主动抖动一次纹理尺寸逼原生侧重建设备。实测这条链路在部分机器上会把
  /// 视频输出纹理变成「发白/发灰的半透明脏帧」：画面内容还在，但整块被一层
  /// 白雾盖住，Flutter 侧无法自愈（重新开关轨道有时能恢复、有时不能）。
  /// 而桌面端「失焦即进入音频模式」又极容易被触发（点一下别的窗口、截图、
  /// 切任务栏都算失焦），于是白屏出现频率很高。
  ///
  /// 结论：桌面端音频模式不再碰视频轨道，也不再抓静帧遮画面——画面照常输出，
  /// 只在需要时停掉常亮 / 挂起弹幕。省下的那点解码开销不值得换来脏纹理。
  bool get keepVideoTrackInAudioMode => !Platform.isAndroid && !Platform.isIOS;

  /// 播放器状态快照（排障日志用）
  String get playerStateSnapshot =>
      'full=${fullScreenState.value} win=${windowFullScreenState.value} '
      'small=${smallWindowState.value} '
      'audio=${audioMode.value}${audioModeManual ? "(manual)" : ""} '
      'vid=${videoTrackEnabledState ? "on" : "off"} '
      'frame=${frozenFrame.value?.length ?? 0}B '
      'tex=${videoController.id.value} '
      'rect=${videoController.rect.value?.width.toInt()}x'
      '${videoController.rect.value?.height.toInt()} '
      'controls=${showControlsState.value} lock=${lockControlsState.value}';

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
    pLog("enterWindowFullScreen", "before[$playerStateSnapshot]");
    fullScreenState.value = false;
    windowFullScreenState.value = true;
    showControls();
    pLog("enterWindowFullScreen(完成)", playerStateSnapshot);
    startStateSnapshot();
    logRenderEnvironment("enterWindowFullScreen");
  }

  /// 退出窗口全屏
  void exitWindowFullScreen() {
    pLog("exitWindowFullScreen", "before[$playerStateSnapshot]");
    windowFullScreenState.value = false;
    pLog("exitWindowFullScreen(完成)", playerStateSnapshot);
    logRenderEnvironment("exitWindowFullScreen");
    if (!fullScreenState.value) {
      stopStateSnapshot();
    }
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
    if (showControlsState.value) {
      pLog("控件栏(隐藏)", playerStateSnapshot);
    }
    showControlsState.value = false;
    hideControlsTimer?.cancel();
  }

  void setLockState() {
    pLog("锁屏按钮(切换)", "before lock=${lockControlsState.value}");
    lockControlsState.value = !lockControlsState.value;
    if (lockControlsState.value) {
      showControlsState.value = false;
    } else {
      showControlsState.value = true;
    }
  }

  /// 显示控制器
  void showControls() {
    if (!showControlsState.value) {
      pLog("控件栏(显示)", playerStateSnapshot);
    }
    showControlsState.value = true;
    resetHideControlsTimer();
  }

  /// 开始隐藏控制器计时
  /// - 当点击控制器上时功能时需要重新计时
  void resetHideControlsTimer() {
    hideControlsTimer?.cancel();

    hideControlsTimer = Timer(const Duration(seconds: 8), hideControls);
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
    floatingChatHideTimer = Timer(const Duration(seconds: 30), () {
      // 用户正在上滚翻看历史时保持显示，不要在其眼前把列表收回
      if (floatingChatDisableAutoScroll.value) {
        resetFloatingChatHideTimer();
        return;
      }
      hideFloatingChat();
    });
  }

  /// 收到新聊天消息：移动端全屏且弹幕关闭时显示悬浮聊天并重新计时
  void onChatMessageReceived() {
    if (!canShowFloatingChat) {
      return;
    }
    // 用户手动关闭后，新消息不再自动弹出（下次点击可重新开启）
    if (AppSettingsController.instance.floatingChatUserClosed.value) {
      return;
    }
    // 列表常驻挂载，滚动位置会保留，无需在恢复显示时重置跟随状态
    floatingChatVisible.value = true;
    resetFloatingChatHideTimer();
    // 用户已上滚查看历史时不打断，否则新消息后滚动到最新
    if (!floatingChatDisableAutoScroll.value) {
      scheduleFloatingChatScrollToLatest();
    }
  }

  /// 点击下半区域显示/隐藏悬浮聊天
  void toggleFloatingChat() {
    if (!canShowFloatingChat) {
      return;
    }
    if (floatingChatVisible.value) {
      hideFloatingChat();
      // 只有用户主动点击关闭才锁定，30 秒自动隐藏不影响新消息弹出
      AppSettingsController.instance.floatingChatUserClosed.value = true;
    } else {
      AppSettingsController.instance.floatingChatUserClosed.value = false;
      // 重新打开时列表回到最新端，恢复跟随
      floatingChatDisableAutoScroll.value = false;
      floatingChatVisible.value = true;
      resetFloatingChatHideTimer();
      // 列表首次挂载在最顶部，需要等布局完成后对齐到最新消息
      scheduleFloatingChatScrollToLatest();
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

    // 排障上下文：白层 / 花屏类问题与视频输出驱动、硬解、缩放模式强相关
    var settings = AppSettingsController.instance;
    pLog(
      "initSystem(播放器环境)",
      "vo=${settings.videoOutputDriver.value} "
          "hwdec=${settings.videoHardwareDecoder.value} "
          "ao=${settings.audioOutputDriver.value} "
          "customOutput=${settings.customPlayerOutput.value} "
          "hardwareDecode=${settings.hardwareDecode.value} "
          "compat=${settings.playerCompatMode.value} "
          "scaleMode=${settings.scaleMode.value} "
          "autoFullScreen=${settings.autoFullScreen.value}",
    );
  }

  /// 释放一些系统状态
  Future resetSystem() async {
    _pipSubscription?.cancel();
    stopStateSnapshot();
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

  /// 音频模式切换中标记
  ///
  /// 最小化 / 失焦会同时触发生命周期回调、窗口监听和每秒后台监控，
  /// 短时间内可能并发调用 enterAudioMode：若第二次调用在第一次「抓帧」还没
  /// 结束时就把视频轨道关掉（vid=no），抓出来的就是一张白帧/空帧，
  /// 而且会在音频模式期间一直盖在画面上。这里用标记把切换串起来。
  bool _audioTransitioning = false;

  /// 静帧看门狗：非音频模式下静帧最多存在 2 秒
  ///
  /// 定时释放依赖 `!audioMode` 判断，一旦有任何竞态把定时器取消掉，
  /// 静帧就再也不会有代码去清理（表现为实时画面上永久盖着一层白/静帧）。
  /// 看门狗不参与业务判断，只做兜底强制释放。
  Timer? _frozenFrameWatchdog;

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
    if (audioMode.value || _audioTransitioning) {
      pLog(
        "enterAudioMode(跳过)",
        "audio=${audioMode.value} transitioning=$_audioTransitioning",
      );
      return;
    }
    _audioTransitioning = true;
    pLog("enterAudioMode(开始)", "manual=$manual $playerStateSnapshot");
    try {
      if (keepVideoTrackInAudioMode) {
        // 桌面端：不关视频轨道、不抓静帧（画面继续实时输出，不产生脏纹理）
        pLog("enterAudioMode(桌面端: 保留视频轨道, 不抓静帧)");
      } else {
        // 抓帧必须在关闭视频解码之前：之后再截就只有黑屏了
        _frozenFrameTimer?.cancel();
        _frozenFrameTimer = null;
        await captureFrozenFrame();
      }
      audioMode.value = true;
      _frozenFrameHoldUntil = null;
      hideFloatingChat();
      danmakuController?.clear();
      // 只听声音，屏幕不需要常亮（失败不影响音频模式生效）
      try {
        await WakelockPlus.disable();
      } catch (e) {
        Log.logPrint(e);
      }
      if (!keepVideoTrackInAudioMode) {
        await setVideoTrackEnabled(false);
      }
      await startAudioNotification();
      pLog("enterAudioMode(完成)", playerStateSnapshot);
    } finally {
      _audioTransitioning = false;
    }
  }

  /// 退出音频模式：恢复视频解码
  Future<void> exitAudioMode({bool manual = false}) async {
    if (manual) {
      audioModeManual = false;
    }
    if (!audioMode.value) {
      pLog("exitAudioMode(跳过:不在音频模式)");
      await stopAudioNotification();
      return;
    }
    pLog("exitAudioMode(开始)", "manual=$manual $playerStateSnapshot");
    audioMode.value = false;
    audioModeManual = false;
    if (keepVideoTrackInAudioMode) {
      // 桌面端进入时没有关过轨道：这里什么都不做，避免
      // vid=auto + 纹理抖动把视频输出重新初始化成脏纹理
      pLog("exitAudioMode(桌面端: 视频轨道从未关闭, 跳过恢复)");
    } else {
      await setVideoTrackEnabled(true);
    }
    if (player.state.playing) {
      await WakelockPlus.enable();
    }
    await stopAudioNotification();
    // 视频重新解码需要一点时间出新帧：先保留静帧，稍后再释放，
    // 避免恢复瞬间闪一下黑屏
    if (frozenFrame.value != null) {
      _frozenFrameHoldUntil =
          DateTime.now().add(const Duration(milliseconds: 1200));
    }
    _releaseFrozenFrame();
    // 退出后再挂一次看门狗：即便延迟释放的定时器被后续的进入/退出取消，
    // 静帧也不会在非音频模式下无限期留在画面上
    _armFrozenFrameWatchdog();
    pLog("exitAudioMode(完成)", playerStateSnapshot);
  }

  /// 抓取当前画面作为音频模式的静帧（仅桌面端，失败静默）
  ///
  /// 带超时兜底：截图内部会等待视频输出就绪，某些流可能长时间不返回，
  /// 不能因此卡住「进入音频模式」。
  Future<void> captureFrozenFrame() async {
    if (Platform.isAndroid || Platform.isIOS || _capturingFrozenFrame) {
      pLog("captureFrozenFrame(跳过)", "capturing=$_capturingFrozenFrame");
      return;
    }
    _capturingFrozenFrame = true;
    final watch = Stopwatch()..start();
    try {
      var bytes = await player
          .screenshot(format: 'image/jpeg')
          .timeout(const Duration(seconds: 1));
      if (bytes != null && bytes.isNotEmpty) {
        // 抓帧期间视频轨道若已被关闭（并发进入的第二次调用会立刻 vid=no），
        // 这张图不可信，直接丢弃，绝不能让它盖在实时画面上。
        if (!videoTrackEnabledState) {
          pLog(
            "captureFrozenFrame(丢弃:抓帧时视频轨道已关闭)",
            "ms=${watch.elapsedMilliseconds} bytes=${bytes.length}",
          );
          return;
        }
        frozenFrame.value = bytes;
        _armFrozenFrameWatchdog();
        _dumpFrozenFrame(bytes);
        // 空白帧识别：mpv 在没有画面（未开播 / vid=no / 输出正在重建）时
        // 也会"成功"返回一张图，但只有 1~3KB，整张是灰白。这种图一旦被当成
        // 静帧铺开，就是整块白屏，所以单独记一条醒目日志。
        if (bytes.length < 20480) {
          pLog(
            "captureFrozenFrame(疑似空白帧)",
            "bytes=${bytes.length} size=${player.state.width}x"
                "${player.state.height} $playerStateSnapshot",
          );
        }
        pLog(
          "captureFrozenFrame(完成)",
          "ms=${watch.elapsedMilliseconds} bytes=${bytes.length} "
              "audio=${audioMode.value}",
        );
        // 抓帧期间若已退出音频模式（例如窗口状态切换导致快速进出音频模式），
        // 此时没有人再释放静帧，会一直盖在视频上，必须在这里补一次释放。
        if (!audioMode.value) {
          _releaseFrozenFrame();
        }
      } else {
        pLog("captureFrozenFrame(空)", "ms=${watch.elapsedMilliseconds}");
      }
    } catch (e) {
      // 未出帧 / 已关闭 / 超时：保持黑屏兜底即可
      pLog("captureFrozenFrame(失败)", "ms=${watch.elapsedMilliseconds} $e");
    } finally {
      _capturingFrozenFrame = false;
    }
  }

  /// 静帧落盘次数（开启日志记录时才落盘，最多保留几张，避免占空间）
  int _frozenFrameDumpCount = 0;

  /// 开启「日志记录」时把抓到的静帧存到 log 目录
  ///
  /// 排查「全屏白色层」时最直接的证据：如果这张 jpg 本身是白的，
  /// 问题就出在抓帧（mpv 输出不可用）；如果是正常画面，白层另有来源。
  Future<void> _dumpFrozenFrame(Uint8List bytes) async {
    if (!AppSettingsController.instance.logEnable.value) {
      return;
    }
    if (_frozenFrameDumpCount >= 5) {
      return;
    }
    _frozenFrameDumpCount++;
    try {
      var dir = await AppDirs.appDataSubdirectory('log');
      var file = File(
        '${dir.path}${Platform.pathSeparator}'
        'frozen_${DateTime.now().millisecondsSinceEpoch}.jpg',
      );
      await file.writeAsBytes(bytes);
      pLog("静帧已保存", file.path);
    } catch (e) {
      Log.logPrint(e);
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
        if (frozenFrame.value != null) {
          pLog("静帧释放(定时)");
        }
        frozenFrame.value = null;
        _frozenFrameHoldUntil = null;
      } else {
        // 仍在音频模式：这一次不能清，看门狗 / 下一次退出会兜底
        pLog("静帧释放(跳过:仍在音频模式)");
      }
    });
  }

  /// 静帧看门狗：非音频模式下强制释放静帧
  void _armFrozenFrameWatchdog() {
    _frozenFrameWatchdog?.cancel();
    _frozenFrameWatchdog = Timer(const Duration(seconds: 2), () {
      _frozenFrameWatchdog = null;
      if (!audioMode.value && frozenFrame.value != null) {
        pLog("静帧看门狗(强制释放)", playerStateSnapshot);
        frozenFrame.value = null;
        _frozenFrameHoldUntil = null;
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
  ///
  /// 注意：桌面端音频模式已经不再调用它（见 [keepVideoTrackInAudioMode]）。
  /// 每次切换都会让 mpv 重建视频输出链路，恢复后纹理有可能停留在
  /// 「发白/发灰的脏帧」上，能用就别用。
  Future<void> setVideoTrackEnabled(bool enabled) async {
    if (videoTrackEnabledState == enabled) {
      pLog("setVideoTrackEnabled(跳过:已是目标状态)", "enabled=$enabled");
      return;
    }
    videoTrackEnabledState = enabled;
    try {
      if (player.platform is NativePlayer) {
        await (player.platform as NativePlayer)
            .setProperty('vid', enabled ? 'auto' : 'no');
        pLog(
          "setVideoTrackEnabled",
          "enabled=$enabled $playerStateSnapshot "
              "size=${player.state.width}x${player.state.height}",
        );
      }
    } catch (e) {
      Log.logPrint(e);
    }
    // 这里曾经在恢复轨道后自动「抖动」一次纹理尺寸（w+2 → w）逼原生侧重建。
    // 实测抖动会在 300ms 内连续两次重建渲染表面，新纹理还来不及被新帧填满，
    // 整块画面就会被一张未初始化/半透明的脏纹理占住（白屏的主要来源之一）。
    // 因此不再自动抖动：需要时用 refreshVideoOutputManually() 手动重建一次。
    if (enabled) {
      pLog("setVideoTrackEnabled(恢复后不自动抖动纹理)", videoOutputSnapshot);
    }
  }

  /// 主动重建一次视频输出（应急用，不再自动触发）
  ///
  /// 原生侧 `CheckAndResize` 只在视频尺寸变化时才重建纹理，
  /// 所以直接用当前尺寸调用 setSize 是空操作：先 +2 再还原，
  /// 让原生侧真正走一次 Resize（不闪黑，因为尺寸几乎不变）。
  Future<void> _refreshVideoOutput(String reason, {int attempt = 0}) async {
    if (Platform.isAndroid || Platform.isIOS) {
      return;
    }
    try {
      final platform = await videoController.platform.future;
      final width = player.state.width ?? 0;
      final height = player.state.height ?? 0;
      if (width <= 0 || height <= 0) {
        // 视频尺寸还没解析出来（刚开播 / 刚切轨道）：稍后重试
        if (attempt < 3) {
          Timer(
            const Duration(milliseconds: 500),
            () => _refreshVideoOutput(reason, attempt: attempt + 1),
          );
        }
        return;
      }
      pLog("视频输出重建(开始)", "$reason size=$width x $height "
          "$videoOutputSnapshot");
      await platform.setSize(width: width + 2, height: height + 2);
      await Future.delayed(const Duration(milliseconds: 120));
      await platform.setSize(width: width, height: height);
      pLog(
        "视频输出重建(完成)",
        "$reason size=$width x $height $videoOutputSnapshot",
      );
    } catch (e) {
      Log.logPrint(e);
      pLog("视频输出重建(失败)", "$reason attempt=$attempt $e");
    }
  }

  /// 视频输出快照（纹理 id / 原生上报的绘制尺寸），排障用
  String get videoOutputSnapshot =>
      'tex=${videoController.id.value} rect=${videoController.rect.value}';

  /// 手动刷新视频输出（应急入口：画面发白 / 花屏 / 卡在上一帧时使用）
  Future<void> refreshVideoOutputManually() async {
    pLog("手动刷新视频输出", playerStateSnapshot);
    await _refreshVideoOutput("manual");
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

  /// 打印窗口真实状态（排障用）
  Future<void> logRealWindowState(String action) async {
    try {
      final full = await windowManager.isFullScreen();
      final maximized = await windowManager.isMaximized();
      final minimized = await windowManager.isMinimized();
      final focused = await windowManager.isFocused();
      pLog(
        action,
        "real[fullScreen=$full maximized=$maximized minimized=$minimized "
            "focused=$focused] $playerStateSnapshot",
      );
    } catch (e) {
      Log.logPrint(e);
    }
  }

  /// 用窗口真实状态纠正 UI 全屏状态
  ///
  /// ESC / 鼠标侧键是直接调用 windowManager.setFullScreen(false) 退出原生全屏的，
  /// 只改了窗口没改 fullScreenState，界面会一直停在全屏布局，
  /// 之后双击也判断成「本来就不在全屏」而重新进入全屏（表现为任务栏闪一下）。
  Future<void> syncFullScreenStateFromWindow() async {
    try {
      final nativeFull = await windowManager.isFullScreen();
      if (!nativeFull && fullScreenState.value) {
        pLog("syncFullScreenState(纠正:窗口已退出全屏)", playerStateSnapshot);
        fullScreenState.value = false;
      }
      if (nativeFull) {
        pLog("syncFullScreenState(窗口仍处于全屏)", playerStateSnapshot);
      }
    } catch (e) {
      Log.logPrint(e);
    }
  }

  /// 进入全屏
  void enterFullScreen() {
    pLog("enterFullScreen(请求)", playerStateSnapshot);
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
    logRealWindowState("enterFullScreen(完成)");
    startStateSnapshot();
    logRenderEnvironment("enterFullScreen");
    //danmakuController?.clear();
  }

  /// 退出全屏
  void exitFull() {
    pLog("exitFull(请求)", playerStateSnapshot);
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
    logRealWindowState("exitFull(完成)");
    logRenderEnvironment("exitFull");
    stopStateSnapshot();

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
      startStateSnapshot();
      logRenderEnvironment("enterSmallWindow");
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
      logRenderEnvironment("exitSmallWindow");
      stopStateSnapshot();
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
  ///
  /// 以窗口真实全屏状态为准：ESC / 侧键直接改窗口状态，UI 状态可能已经失配，
  /// 只看 fullScreenState 会把「想退出」判断成「想进入」。
  void onDoubleTap(TapDownDetails details) {
    if (lockControlsState.value) {
      pLog("双击(忽略:控制器已锁定)");
      return;
    }
    pLog("双击(触发)", playerStateSnapshot);
    _toggleFullScreenByDoubleTap();
  }

  Future<void> _toggleFullScreenByDoubleTap() async {
    bool nativeFull = false;
    try {
      nativeFull = await windowManager.isFullScreen();
    } catch (e) {
      Log.logPrint(e);
    }
    pLog("双击全屏切换", "nativeFull=$nativeFull $playerStateSnapshot");
    if (windowFullScreenState.value) {
      exitWindowFullScreen();
    } else if (nativeFull || fullScreenState.value) {
      // 原生窗口还在全屏，或者 UI 认为自己在全屏：都走退出，顺带把状态对齐
      exitFull();
      _verifyExitedFullScreen();
    } else {
      enterFullScreen();
    }
    logRealWindowState("双击全屏切换(处理后)");
  }

  /// 双击退出全屏后的兜底核对
  ///
  /// setFullScreen 是异步的平台调用，偶尔（刚切过全屏 / 刚失焦恢复）没生效，
  /// 表现就是「双击了但还在全屏，只有任务栏闪一下」。这里 300ms 后核对真实状态，
  /// 仍处于全屏且 UI 也认为已退出时再退一次。
  void _verifyExitedFullScreen() {
    Future.delayed(const Duration(milliseconds: 300), () async {
      try {
        if (fullScreenState.value) {
          // 期间又进入全屏（用户再次双击），不打扰
          return;
        }
        final stillFull = await windowManager.isFullScreen();
        if (!stillFull) {
          return;
        }
        pLog("双击退出全屏(兜底重试)", playerStateSnapshot);
        await windowManager.setFullScreen(false);
        await logRealWindowState("双击退出全屏(重试后)");
      } catch (e) {
        Log.logPrint(e);
      }
    });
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

  // ===== 桌面端：左键上下拖动 / 滚轮调节内部音量 =====
  double? _desktopVolumeDragStartY;
  double? _desktopVolumeDragStartValue;
  bool _desktopVolumeDragging = false;
  Timer? _desktopVolumeTipTimer;

  /// 应用内部音量（0-100）并显示提示
  void _applyDesktopVolume(double value) {
    var v = value.clamp(0.0, 100.0).round().toDouble();
    final settings = AppSettingsController.instance;
    if (v != settings.playerVolume.value) {
      player.setVolume(v);
      settings.setPlayerVolume(v);
    }
    gestureTipText.value = "音量 ${v.toInt()}%";
    showGestureTip.value = true;
    _desktopVolumeTipTimer?.cancel();
    _desktopVolumeTipTimer = Timer(const Duration(milliseconds: 1200), () {
      showGestureTip.value = false;
    });
  }

  // ===== 桌面端：原始指针级双击识别 =====
  //
  // 为什么不用 GestureDetector.onDoubleTap：
  // 播放器区域的命中链上叠了很多层（弹幕画布、透明手势层、控件栏、
  // AnimatedPositioned 动画），双击识别器要靠手势竞技场裁决，任何一层
  // 抢先 accept 都会让双击直接失效，而且 Dart 侧连回调都收不到（日志里
  // 完全没有「双击(触发)」记录）。这里直接在 Listener 的原始指针事件里
  // 自己判「两次左键按下在 320ms / 8px 内」，不参与竞技场，必中。
  DateTime? _lastDesktopClickTime;
  Offset? _lastDesktopClickPosition;

  /// 双击判定间隔
  static const Duration _desktopDoubleClickInterval =
      Duration(milliseconds: 320);

  /// 双击判定允许的位置误差（逻辑像素）
  static const double _desktopDoubleClickSlop = 8;

  /// 桌面端指针按下统一入口（播放器最外层 Listener 调用）
  ///
  /// 优先级：双击（切全屏）> 右键（切窗口全屏）> 左键（记录音量拖动起点）
  /// [allowDoubleClick] 为 false 时不参与双击判定（例如按在控件栏的按钮区），
  /// 但仍会正常记录音量拖动起点。
  void onDesktopPointerDown(
    int buttons,
    Offset position, {
    bool allowDoubleClick = true,
  }) {
    final isPrimary = buttons & kPrimaryButton != 0;
    final isSecondary = buttons & kSecondaryButton != 0;
    final now = DateTime.now();
    final lastTime = _lastDesktopClickTime;
    final lastPosition = _lastDesktopClickPosition;
    var gapMs = -1;
    var deltaPx = -1.0;
    var isDoubleClick = false;
    if (allowDoubleClick && isPrimary && lastTime != null && lastPosition != null) {
      gapMs = now.difference(lastTime).inMilliseconds;
      deltaPx = (position - lastPosition).distance;
      isDoubleClick = gapMs <= _desktopDoubleClickInterval.inMilliseconds &&
          deltaPx <= _desktopDoubleClickSlop;
    }
    pLog(
      "桌面指针按下",
      "buttons=$buttons primary=$isPrimary secondary=$isSecondary "
          "pos=(${position.dx.toStringAsFixed(0)},"
          "${position.dy.toStringAsFixed(0)}) "
          "gapMs=$gapMs deltaPx=${deltaPx.toStringAsFixed(1)} "
          "allowDouble=$allowDoubleClick double=$isDoubleClick "
          "$playerStateSnapshot",
    );
    if (isDoubleClick) {
      _lastDesktopClickTime = null;
      _lastDesktopClickPosition = null;
      // 双击不该顺带改音量：清掉拖动起点
      onDesktopVolumeDragEnd();
      pLog("双击(原始指针识别)", playerStateSnapshot);
      _toggleFullScreenByDoubleTap();
      return;
    }
    if (isPrimary) {
      _lastDesktopClickTime = now;
      _lastDesktopClickPosition = position;
      onDesktopVolumeDragDown(position.dy);
    } else if (isSecondary) {
      _lastDesktopClickTime = null;
      _lastDesktopClickPosition = null;
      toggleWindowFullScreen();
    }
  }

  /// 左键按下：记录音量拖动起点
  void onDesktopVolumeDragDown(double y) {
    _desktopVolumeDragStartY = y;
    _desktopVolumeDragStartValue =
        AppSettingsController.instance.playerVolume.value;
    _desktopVolumeDragging = false;
  }

  /// 左键拖动：向上移动增大音量（拖动半个屏幕高度约为满量程）
  void onDesktopVolumeDragMove(double y) {
    final startY = _desktopVolumeDragStartY;
    final startValue = _desktopVolumeDragStartValue;
    if (startY == null || startValue == null) {
      return;
    }
    final dy = startY - y; // 向上为正
    if (!_desktopVolumeDragging && dy.abs() < 6) {
      // 阈值放大到 6px：鼠标点一下时的抖动（1~4px）不该改音量，
      // 否则单击/双击时音量会被悄悄改掉
      return;
    }
    if (!_desktopVolumeDragging) {
      pLog(
        "音量拖动(开始)",
        "startY=${startY.toStringAsFixed(1)} y=${y.toStringAsFixed(1)} "
            "dy=${dy.toStringAsFixed(1)} base=${startValue.toStringAsFixed(0)}",
      );
    }
    _desktopVolumeDragging = true;
    _applyDesktopVolume(startValue + dy / Get.height * 200);
  }

  void onDesktopVolumeDragEnd() {
    if (_desktopVolumeDragging) {
      pLog(
        "音量拖动(结束)",
        "volume=${AppSettingsController.instance.playerVolume.value.toStringAsFixed(0)}",
      );
    }
    _desktopVolumeDragStartY = null;
    _desktopVolumeDragStartValue = null;
    _desktopVolumeDragging = false;
  }

  /// 桌面滚轮：向上滚动增大音量（Windows 上向上滚动 scrollDelta.dy 为负）
  void onDesktopWheel(double scrollDelta) {
    _applyDesktopVolume(
      AppSettingsController.instance.playerVolume.value - scrollDelta / 8,
    );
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
    floatingChatScrollController.addListener(onFloatingChatScroll);
    //设置音量
    player.setVolume(AppSettingsController.instance.playerVolume.value);
    observeVideoOutput();
    super.onInit();
  }

  // ===== 视频输出（纹理）变化观测 =====
  //
  // 白屏排查的核心证据：Flutter 侧到底在画哪个纹理、纹理的绘制尺寸是多少。
  // 纹理 id / rect 只在原生侧重建设备时变化，量很小，可以放心常驻监听。
  int? _loggedTextureId;
  Rect? _loggedTextureRect;
  bool _videoOutputObserverAttached = false;

  void observeVideoOutput() {
    if (Platform.isAndroid || Platform.isIOS || _videoOutputObserverAttached) {
      return;
    }
    _videoOutputObserverAttached = true;
    videoController.id.addListener(_onTextureIdChanged);
    videoController.rect.addListener(_onTextureRectChanged);
    _logVideoOutputChange("初始化");
  }

  void _onTextureIdChanged() => _logVideoOutputChange("纹理id");

  void _onTextureRectChanged() => _logVideoOutputChange("绘制尺寸");

  /// 把 mpv 的关键日志单独以 `[P]` 前缀再记一份
  ///
  /// 白屏/花屏真正的原因都在渲染链路里：EGL surface 是否创建成功、
  /// hwdec 选了哪条路径（d3d11va / d3d11va-copy / 软解）、VO 用什么像素格式、
  /// 有没有 Resize。这些平时混在几千行普通 mpv 日志里，出问题后基本翻不到，
  /// 这里按前缀/关键字筛出来单独留一份。
  void logMpvCritical(PlayerLog event) {
    if (Platform.isAndroid || Platform.isIOS) {
      return;
    }
    final level = event.level.toLowerCase();
    final text = event.text;
    final isCritical = level == 'error' ||
        level == 'fatal' ||
        text.contains('EGL') ||
        text.contains('urface') ||
        text.contains('hwdec') ||
        text.contains('VO:') ||
        text.contains('esize') ||
        text.contains('exture');
    if (!isCritical) {
      return;
    }
    pLog("mpv/${event.prefix}", "${event.level} $text");
  }

  void _logVideoOutputChange(String source) {
    final id = videoController.id.value;
    final rect = videoController.rect.value;
    if (id == _loggedTextureId && rect == _loggedTextureRect) {
      return;
    }
    final wasNull = _loggedTextureId;
    _loggedTextureId = id;
    _loggedTextureRect = rect;
    final detail = "tex=$id rect=$rect prevTex=$wasNull "
        "decode=${player.state.width}x${player.state.height} "
        "vp=${player.state.videoParams} $playerStateSnapshot";
    // 监听回调可能落在 build 期间，日志会写进 RxList，延后到本帧结束再记
    WidgetsBinding.instance.addPostFrameCallback((_) {
      pLog("视频输出变化($source)", detail);
    });
  }

  StreamSubscription<String>? _errorSubscription;
  StreamSubscription? _completedSubscription;
  StreamSubscription? _widthSubscription;
  StreamSubscription? _heightSubscription;
  StreamSubscription? _logSubscription;
  StreamSubscription? _playingSubscription;
  StreamSubscription? _videoParamsSubscription;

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
      logMpvCritical(event);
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
    // 视频参数（像素格式 / hwdec / 色彩信息）变化：白屏时如果这里紧跟着
    // 发生切换，基本就锁定是解码/输出格式变了（例如 d3d11va → 软解）
    _videoParamsSubscription = player.stream.videoParams.listen((event) {
      if (Platform.isAndroid || Platform.isIOS) {
        return;
      }
      final detail = "vp=$event $playerStateSnapshot";
      WidgetsBinding.instance.addPostFrameCallback((_) {
        pLog("视频参数变化", detail);
      });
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
    _videoParamsSubscription?.cancel();

    if (_videoOutputObserverAttached) {
      videoController.id.removeListener(_onTextureIdChanged);
      videoController.rect.removeListener(_onTextureRectChanged);
      _videoOutputObserverAttached = false;
    }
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
    stopStateSnapshot();
    hideFloatingChat();
    _frozenFrameTimer?.cancel();
    _frozenFrameTimer = null;
    _frozenFrameWatchdog?.cancel();
    _frozenFrameWatchdog = null;
    _frozenFrameHoldUntil = null;
    frozenFrame.value = null;
    if (windowFullScreenState.value) {
      exitWindowFullScreen();
    }
    if (smallWindowState.value) {
      exitSmallWindow();
    }
    disposeStream();
    disposeDanmakuController();
    floatingChatScrollController.dispose();
    await resetSystem();
    await player.dispose();
    super.onClose();
  }
}
