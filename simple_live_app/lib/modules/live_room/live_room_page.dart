import 'dart:io';

import 'package:floating/floating.dart';
import 'package:flutter/material.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:lottie/lottie.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:remixicon/remixicon.dart';
import 'package:simple_live_app/app/app_style.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/app/utils.dart';
import 'package:simple_live_app/modules/live_room/live_room_controller.dart';
import 'package:simple_live_app/modules/live_room/player/player_controls.dart';
import 'package:simple_live_app/widgets/net_image.dart';
import 'package:simple_live_app/widgets/settings/settings_action.dart';
import 'package:simple_live_app/widgets/settings/settings_card.dart';
import 'package:simple_live_app/widgets/settings/settings_number.dart';
import 'package:simple_live_app/widgets/settings/settings_switch.dart';
import 'package:simple_live_app/widgets/superchat_card.dart';

class LiveRoomPage extends GetView<LiveRoomController> {
  const LiveRoomPage({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final page = Obx(
      () {
        if (controller.loadError.value) {
          return Scaffold(
            appBar: AppBar(
              title: const Text("直播间加载失败"),
            ),
            body: Padding(
              padding: AppStyle.edgeInsetsA12,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  LottieBuilder.asset(
                    'assets/lotties/error.json',
                    height: 140,
                    repeat: false,
                  ),
                  const Text(
                    "直播间加载失败",
                    textAlign: TextAlign.center,
                  ),
                  AppStyle.vGap4,
                  Text(
                    controller.error?.toString() ?? "未知错误",
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                  AppStyle.vGap4,
                  Text(
                    "${controller.rxSite.value.id} - ${controller.rxRoomId.value}",
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      TextButton.icon(
                        onPressed: controller.copyErrorDetail,
                        icon: const Icon(Remix.file_copy_line),
                        label: const Text("复制信息"),
                      ),
                      TextButton.icon(
                        onPressed: controller.refreshRoom,
                        icon: const Icon(Remix.refresh_line),
                        label: const Text("刷新"),
                      ),
                    ],
                  )
                ],
              ),
            ),
          );
        }
        if (controller.isFullScreenUI) {
          return PopScope(
            canPop: false,
            onPopInvokedWithResult: (e, r) {
              if (controller.windowFullScreenState.value) {
                controller.exitWindowFullScreen();
              } else {
                controller.exitFull();
              }
            },
            // 全屏播放页必须自己压一块纯黑底：
            // 窗口全屏时画面上只剩 Video，一旦视频纹理还没出帧 / 正在重建，
            // 露出来的就是 Scaffold 的 scaffoldBackgroundColor。
            // 亮色主题（跟随系统）下那是纯白，看起来就是"整块视频被洗白"，
            // 未开播的直播间更是直接一片白（"未开播"还是白字，直接看不见）。
            child: Scaffold(
              backgroundColor: Colors.black,
              body: buildMediaPlayer(),
            ),
          );
        } else {
          return buildPageUI();
        }
      },
    );
    if (!Platform.isAndroid) {
      return page;
    }
    return PiPSwitcher(
      floating: controller.pip,
      childWhenDisabled: page,
      childWhenEnabled: buildMediaPlayer(),
    );
  }

  Widget buildPageUI() {
    return OrientationBuilder(
      builder: (context, orientation) {
        final body = orientation == Orientation.portrait
            ? buildPhoneUI(context)
            : buildTabletUI(context);
        return Scaffold(
          // edgeToEdge 下内容会延伸到状态栏，仅非全屏页顶部退避状态栏
          body: Platform.isAndroid
              ? SafeArea(
                  top: true,
                  bottom: false,
                  left: false,
                  right: false,
                  child: body,
                )
              : body,
        );
      },
    );
  }

  Widget buildPhoneUI(BuildContext context) {
    final scaleMode = AppSettingsController.instance.scaleMode.value;
    final sourceWidth = controller.player.state.width;
    final sourceHeight = controller.player.state.height;

    final isMobile = Platform.isAndroid || Platform.isIOS;
    // isVertical 由播放器宽高事件驱动，读取它可在视频尺寸就绪后触发重建
    final isPortraitVideo = controller.isVertical.value;
    // 移动端 + 等比缩放 + 非全屏 + 非横屏视频：播放器高度跟随视频等比高度
    final adaptVideoHeight = scaleMode == 0 &&
        isMobile &&
        !controller.isFullScreenUI &&
        isPortraitVideo &&
        sourceWidth != null &&
        sourceHeight != null &&
        sourceHeight > 0;

    late final Widget player;
    if (adaptVideoHeight) {
      final screenWidth = MediaQuery.sizeOf(context).width;
      final maxHeight = MediaQuery.sizeOf(context).height * 0.6;
      final aspectRatio = sourceWidth / sourceHeight;
      // 视频宽度铺满屏幕时的高度
      final heightAtFullWidth = screenWidth / aspectRatio;
      if (heightAtFullWidth < maxHeight) {
        // 宽度已铺满屏幕且高度低于上限：播放器高度 = 视频高度
        player = SizedBox(
          width: screenWidth,
          height: heightAtFullWidth,
          child: buildMediaPlayer(),
        );
      } else {
        // 高度达到上限：播放器高度 = 屏幕 60%，宽度按视频比例自适应
        player = SizedBox(
          width: maxHeight * aspectRatio,
          height: maxHeight,
          child: buildMediaPlayer(),
        );
      }
    } else {
      // 其他画面尺寸 / 横屏视频 / 桌面端：保持提交前的 16:9 规则
      player = AspectRatio(
        aspectRatio: 16 / 9,
        child: buildMediaPlayer(),
      );
    }

    return Column(
      children: [
        player,
        buildUserProfile(context),
        buildMessageArea(),
      ],
    );
  }

  Widget buildTabletUI(BuildContext context) {
    return Column(
      children: [
        Expanded(
          child: Row(
            children: [
              Expanded(
                child: buildMediaPlayer(),
              ),
              SizedBox(
                width: 300,
                child: Column(
                  children: [
                    buildUserProfile(context),
                    buildMessageArea(),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget buildMediaPlayer() {
    var boxFit = BoxFit.contain;
    double? aspectRatio;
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
    // 播放器区域强制压一块纯黑底（Stack 尺寸跟随父级，ColoredBox 会铺满）：
    // Video 内部那层 fill 只有在拿到纹理/rect 之后才真正铺开，视频还没出帧、
    // 刚切清晰度、或未开播时都会露出下层背景。桌面端页面背景跟随系统主题，
    // 亮色主题下是纯白 —— 这就是"整块视频被洗白 / 未开播窗口全屏一片白"的来源。
    return LayoutBuilder(
      builder: (context, constraints) {
        _logPlayerLayout(constraints);
        return _buildMediaPlayerBody(boxFit, aspectRatio);
      },
    );
  }

  /// 记录播放器布局尺寸（只在变化时打点）
  ///
  /// 白屏排查必须知道"播放器到底被布局成了多大"：如果它和窗口客户区不一致，
  /// 露出来的就是窗口/主题背景；如果它是 0x0，那 Video 根本不会画。
  void _logPlayerLayout(BoxConstraints constraints) {
    if (constraints.maxWidth == controller.loggedPlayerWidth &&
        constraints.maxHeight == controller.loggedPlayerHeight) {
      return;
    }
    final first = controller.loggedPlayerWidth == null;
    controller.loggedPlayerWidth = constraints.maxWidth;
    controller.loggedPlayerHeight = constraints.maxHeight;
    final detail = "size=${constraints.maxWidth.toStringAsFixed(1)}x"
        "${constraints.maxHeight.toStringAsFixed(1)} "
        "min=${constraints.minWidth.toStringAsFixed(1)}x"
        "${constraints.minHeight.toStringAsFixed(1)} first=$first "
        "${controller.playerStateSnapshot}";
    WidgetsBinding.instance.addPostFrameCallback((_) {
      controller.pLog("播放器布局", detail);
    });
  }

  Widget _buildMediaPlayerBody(BoxFit boxFit, double? aspectRatio) {
    return ColoredBox(
      color: Colors.black,
      child: Stack(
        children: [
          // 必须用 Obx 单独包裹 Video：本方法在 OrientationBuilder / PiPSwitcher
          // 的回调里构建，那里读到的 Rx 不会被页面外层 Obx 追踪，音频模式切换后
          // Video 不会重建、配置不更新，进后台依旧被 media_kit 暂停。
          // Obx 内读取 audioMode / playerAutoPause，切换时实时更新 Video 配置；
          // Video 使用 GlobalKey，重建不中断播放。
          Obx(
            () {
              // （移动端）「进入后台自动暂停」开启时，进后台暂停播放；
              // 音频模式下（含手动开启）进后台应继续播放音频，不暂停
              final pauseOnBackground =
                  AppSettingsController.instance.playerAutoPause.value &&
                      !controller.audioMode.value;
              return Video(
                key: controller.globalPlayerKey,
                controller: controller.videoController,
                pauseUponEnteringBackgroundMode: pauseOnBackground,
                resumeUponEnteringForegroundMode: pauseOnBackground,
                controls: (state) {
                  return playerControls(state, controller);
                },
                aspectRatio: aspectRatio,
                fit: boxFit,
                // 自己实现
                wakelock: false,
              );
            },
          ),
          Obx(
            () => Visibility(
              visible: !controller.liveStatus.value,
              child: const Center(
                child: Text(
                  "未开播",
                  style: TextStyle(fontSize: 16, color: Colors.white),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget buildUserProfile(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        border: Border(
          top: BorderSide(
            color: Colors.grey.withAlpha(25),
          ),
          bottom: BorderSide(
            color: Colors.grey.withAlpha(25),
          ),
        ),
      ),
      padding: AppStyle.edgeInsetsA8.copyWith(
        left: 12,
        right: 12,
      ),
      child: Obx(
        () => Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Container(
              decoration: BoxDecoration(
                border: Border.all(color: Colors.grey.withAlpha(50)),
                borderRadius: AppStyle.radius24,
              ),
              child: NetImage(
                controller.detail.value?.userAvatar ?? "",
                width: 48,
                height: 48,
                borderRadius: 24,
              ),
            ),
            AppStyle.hGap12,
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          controller.detail.value?.userName ?? "",
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      AppStyle.hGap4,
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Remix.fire_fill,
                            size: 20,
                            color: Colors.orange,
                          ),
                          AppStyle.hGap4,
                          Text(
                            Utils.onlineToString(
                              controller.detail.value?.online ?? 0,
                            ),
                            style: const TextStyle(fontSize: 14),
                          ),
                        ],
                      ),
                    ],
                  ),
                  AppStyle.vGap4,
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          controller.detail.value?.title ?? "直播间",
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      buildFollowButton(),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget buildMessageArea() {
    return Expanded(
      child: Obx(
        () => Stack(
          children: [
            ListView.separated(
              controller: controller.scrollController,
              separatorBuilder: (_, i) => Obx(
                () => SizedBox(
                  // *2与原来的EdgeInsets.symmetric(vertical: )做兼容
                  height: AppSettingsController.instance.chatTextGap.value * 2,
                ),
              ),
              padding: AppStyle.edgeInsetsA12,
              itemCount: controller.messages.length,
              itemBuilder: (_, i) {
                var item = controller.messages[i];
                return buildMessageItem(item);
              },
            ),
            Visibility(
              visible: controller.disableAutoScroll.value,
              child: Positioned(
                right: 12,
                bottom: Platform.isAndroid || Platform.isIOS ? 64 : 12,
                child: ElevatedButton.icon(
                  onPressed: () {
                    controller.disableAutoScroll.value = false;
                    controller.chatScrollToBottom();
                  },
                  icon: const Icon(Icons.expand_more),
                  label: const Text("最新"),
                ),
              ),
            ),
            // 移动端非全屏时，聊天区右下角的悬浮全屏按钮（仅图标）
            if (Platform.isAndroid || Platform.isIOS)
              Positioned(
                right: 12,
                bottom: 12,
                child: InkWell(
                  onTap: controller.enterFullScreen,
                  child: Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: Colors.black54,
                      borderRadius: AppStyle.radius24,
                    ),
                    child: const Icon(
                      Remix.fullscreen_line,
                      color: Colors.white,
                      size: 22,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget buildMessageItem(ChatListItem item) {
    // SC 醒目留言卡片，跟随聊天滚动
    var superChat = item.superChat;
    if (superChat != null) {
      return SuperChatCard(superChat, onExpire: () {});
    }
    var message = item.message!;
    if (message.userName == "LiveSysMessage") {
      return Obx(
        () => Text(
          message.message,
          style: TextStyle(
            color: Colors.grey,
            fontSize: AppSettingsController.instance.chatTextSize.value,
          ),
        ),
      );
    }

    return Obx(
      () => AppSettingsController.instance.chatBubbleStyle.value
          ? Row(
              mainAxisAlignment: MainAxisAlignment.start,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Flexible(
                  child: Container(
                    decoration: BoxDecoration(
                      color: Colors.blueGrey.withAlpha(25),
                      //borderRadius: AppStyle.radius8,
                      borderRadius: const BorderRadius.only(
                        topRight: Radius.circular(12),
                        bottomLeft: Radius.circular(12),
                        bottomRight: Radius.circular(12),
                      ),
                    ),
                    padding:
                        AppStyle.edgeInsetsA4.copyWith(left: 12, right: 12),
                    child: Text.rich(
                      TextSpan(
                        text: AppSettingsController
                                .instance.chatShowUserName.value
                            ? "${message.userName}："
                            : "",
                        style: TextStyle(
                          color: Colors.grey,
                          fontSize:
                              AppSettingsController.instance.chatTextSize.value,
                        ),
                        children: [
                          TextSpan(
                            text: message.message,
                            style: TextStyle(
                              color: Get.isDarkMode
                                  ? Colors.white
                                  : AppColors.black333,
                            ),
                          )
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            )
          : Text.rich(
              TextSpan(
                text: AppSettingsController.instance.chatShowUserName.value
                    ? "${message.userName}："
                    : "",
                style: TextStyle(
                  color: Colors.grey,
                  fontSize: AppSettingsController.instance.chatTextSize.value,
                ),
                children: [
                  TextSpan(
                    text: message.message,
                    style: TextStyle(
                      color: Get.isDarkMode ? Colors.white : AppColors.black333,
                    ),
                  )
                ],
              ),
            ),
    );
  }

  Widget buildSettings() {
    return ListView(
      padding: AppStyle.edgeInsetsA12,
      children: [
        Padding(
          padding: AppStyle.edgeInsetsA12,
          child: Text(
            "播放",
            style: Get.textTheme.titleSmall,
          ),
        ),
        SettingsCard(
          child: Obx(
            () => SettingsAction(
              title: "分辨率",
              value: controller.currentQualityInfo.value.isEmpty
                  ? "加载中"
                  : controller.currentQualityInfo.value,
              onTap: controller.showQualitySheet,
            ),
          ),
        ),
        Obx(
          () => Visibility(
            visible: controller.autoExitEnable.value,
            child: ListTile(
              leading: const Icon(Icons.timer_outlined),
              visualDensity: VisualDensity.compact,
              title: Text("${parseDuration(controller.countdown.value)}后自动关闭"),
            ),
          ),
        ),
        Padding(
          padding: AppStyle.edgeInsetsA12,
          child: Text(
            "聊天区",
            style: Get.textTheme.titleSmall,
          ),
        ),
        SettingsCard(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Obx(
                () => SettingsNumber(
                  title: "文字大小",
                  value:
                      AppSettingsController.instance.chatTextSize.value.toInt(),
                  min: 8,
                  max: 36,
                  onChanged: (e) {
                    AppSettingsController.instance
                        .setChatTextSize(e.toDouble());
                  },
                ),
              ),
              AppStyle.divider,
              Obx(
                () => SettingsNumber(
                  title: "上下间隔",
                  value:
                      AppSettingsController.instance.chatTextGap.value.toInt(),
                  min: 0,
                  max: 12,
                  onChanged: (e) {
                    AppSettingsController.instance.setChatTextGap(e.toDouble());
                  },
                ),
              ),
              AppStyle.divider,
              Obx(
                () => SettingsSwitch(
                  title: "气泡样式",
                  value: AppSettingsController.instance.chatBubbleStyle.value,
                  onChanged: (e) {
                    AppSettingsController.instance.setChatBubbleStyle(e);
                  },
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: AppStyle.edgeInsetsA12,
          child: Text(
            "更多设置",
            style: Get.textTheme.titleSmall,
          ),
        ),
        SettingsCard(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SettingsAction(
                title: "关键词屏蔽",
                onTap: controller.showDanmuShield,
              ),
              AppStyle.divider,
              SettingsAction(
                title: "弹幕设置",
                onTap: controller.showDanmuSettingsSheet,
              ),
              AppStyle.divider,
              SettingsAction(
                title: "定时关闭",
                onTap: controller.showAutoExitSheet,
              ),
              AppStyle.divider,
              SettingsAction(
                title: "画面尺寸",
                onTap: controller.showPlayerSettingsSheet,
              ),
            ],
          ),
        ),
        Padding(
          padding: AppStyle.edgeInsetsA12,
          child: Text(
            "其它",
            style: Get.textTheme.titleSmall,
          ),
        ),
        SettingsCard(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SettingsAction(
                title: "复制链接",
                onTap: controller.copyUrl,
              ),
              AppStyle.divider,
              SettingsAction(
                title: "播放信息",
                onTap: controller.showDebugInfo,
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
      ],
    );
  }

  Widget buildFollowButton() {
    return Obx(
      () {
        // 已关注的主播不再显示关注按钮
        if (controller.followed.value) {
          return const SizedBox.shrink();
        }
        return IconButton(
          tooltip: "关注主播",
          onPressed: () {
            controller.followUser();
            SmartDialog.showToast("关注成功");
          },
          icon: const Icon(
            Remix.heart_line,
            color: Colors.red,
            size: 22,
          ),
          visualDensity: VisualDensity.compact,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
        );
      },
    );
  }

  String parseDuration(int sec) {
    // 转为时分秒
    var h = sec ~/ 3600;
    var m = (sec % 3600) ~/ 60;
    var s = sec % 60;
    if (h > 0) {
      return "${h.toString().padLeft(2, '0')}小时${m.toString().padLeft(2, '0')}分钟${s.toString().padLeft(2, '0')}秒";
    }
    if (m > 0) {
      return "${m.toString().padLeft(2, '0')}分钟${s.toString().padLeft(2, '0')}秒";
    }
    return "${s.toString().padLeft(2, '0')}秒";
  }
}
