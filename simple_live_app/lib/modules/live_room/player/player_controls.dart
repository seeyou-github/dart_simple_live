import 'dart:io';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:canvas_danmaku/canvas_danmaku.dart';
import 'package:remixicon/remixicon.dart';
import 'package:simple_live_app/app/app_style.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/app/utils.dart';
import 'package:simple_live_app/modules/live_room/live_room_controller.dart';
import 'package:simple_live_app/modules/settings/danmu_settings_page.dart';
import 'package:simple_live_app/routes/route_path.dart';
import 'package:simple_live_app/services/follow_service.dart';
import 'package:simple_live_app/widgets/desktop_refresh_button.dart';
import 'package:simple_live_app/widgets/follow_user_item.dart';

/// 退出当前播放器窗口模式：窗口全屏 / 小窗 / 系统全屏
void _exitPlayerWindowMode(LiveRoomController controller) {
  if (controller.windowFullScreenState.value) {
    controller.exitWindowFullScreen();
  } else if (controller.smallWindowState.value) {
    controller.exitSmallWindow();
  } else {
    controller.exitFull();
  }
}

/// 移动端底栏清晰度只显示前两个字（如「原画1080P60」->「原画」）
String _displayQuality(LiveRoomController controller) {
  final value = controller.currentQualityInfo.value;
  if ((Platform.isAndroid || Platform.isIOS) && value.length > 2) {
    return value.substring(0, 2);
  }
  return value;
}

/// 播放器顶部控制栏：全屏 / 窗口全屏 / 非全屏共用
Widget buildPlayerTopBar(
  LiveRoomController controller,
  EdgeInsets padding, {
  required VoidCallback onBack,
}) {
  return Container(
    height: 48 + padding.top,
    padding: EdgeInsets.only(
      left: padding.left + 12,
      right: padding.right + 12,
      top: padding.top,
    ),
    decoration: const BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.bottomCenter,
        end: Alignment.topCenter,
        colors: [
          Colors.transparent,
          Colors.black87,
        ],
      ),
    ),
    child: Row(
      children: [
        IconButton(
          onPressed: onBack,
          icon: const Icon(
            Icons.arrow_back,
            color: Colors.white,
            size: 24,
          ),
        ),
        AppStyle.hGap12,
        Expanded(
          child: Text(
            "${controller.detail.value?.title} - ${controller.detail.value?.userName}",
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white, fontSize: 16),
          ),
        ),
        AppStyle.hGap12,
        // 移动端音频模式按钮放在「更多」左侧
        buildAudioModeButton(controller),
        PopupMenuButton<int>(
          icon: const Icon(
            Icons.more_horiz,
            color: Colors.white,
            size: 24,
          ),
          onSelected: (value) {
            switch (value) {
              case 1:
                Get.toNamed(RoutePath.kSettingsAutoExit);
                break;
              case 2:
                showPlayerSettings(controller);
                break;
              case 3:
                controller.copyUrl();
                break;
              case 4:
                controller.showDebugInfo();
                break;
              case 5:
                controller.enablePIP();
                break;
            }
          },
          itemBuilder: (context) => [
            PopupMenuItem(
              value: 1,
              child: Obx(
                () {
                  final settings = AppSettingsController.instance;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text("定时关闭"),
                      if (settings.autoExitEnable.value &&
                          settings.autoExitRemaining.value > 0)
                        Text(
                          "倒计时: ${Utils.formatCountdown(settings.autoExitRemaining.value)}",
                          style: Get.textTheme.bodySmall,
                        ),
                    ],
                  );
                },
              ),
            ),
            const PopupMenuItem(value: 2, child: Text("画面尺寸")),
            // 悬浮窗仅移动端可用，桌面端隐藏
            if (Platform.isAndroid || Platform.isIOS)
              const PopupMenuItem(value: 5, child: Text("悬浮窗")),
            const PopupMenuItem(value: 3, child: Text("复制链接")),
            const PopupMenuItem(value: 4, child: Text("播放信息")),
          ],
        ),
      ],
    ),
  );
}

/// 移动端全屏、弹幕关闭时悬浮显示的聊天列表
Widget _buildFloatingChatList(LiveRoomController controller) {
  return Stack(
    children: [
      // 正序列表（旧消息在上、最新消息在最底部），并用底对齐保证消息少时也贴着底部。
      // 关键：新消息追加在末尾，不会推移已有内容，用户上滚看历史时位置才不会被顶走。
      Align(
        alignment: Alignment.bottomCenter,
        child: ListView.builder(
          controller: controller.floatingChatScrollController,
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          itemCount: controller.messages.length,
          itemBuilder: (_, i) {
            final item = controller.messages[i];
            final message = item.message?.message ?? item.superChat?.message ?? "";
            final userName = item.message?.userName ?? item.superChat?.userName ?? "";
            return Obx(
              () {
                final showName =
                    AppSettingsController.instance.chatShowUserName.value;
                // widthFactor=1 让圆角背景只包裹文字本身，而不是撑满整行
                return Align(
                  alignment: Alignment.centerLeft,
                  widthFactor: 1,
                  child: Container(
                    margin: const EdgeInsets.only(bottom: 6),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: Colors.black.withAlpha(60),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      showName && userName.isNotEmpty
                          ? "$userName：$message"
                          : message,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Color(0xFFEEEEEE),
                        fontSize: 14,
                      ),
                    ),
                  ),
                );
              },
            );
          },
        ),
      ),
      // 用户上滚查看历史时显示向下箭头，点击回到最新消息
      Obx(
        () => controller.floatingChatDisableAutoScroll.value
            ? Positioned(
                right: 12,
                bottom: 8,
                child: GestureDetector(
                  onTap: controller.resumeFloatingChatAutoScroll,
                  child: Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: Colors.black.withAlpha(140),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.expand_more,
                      color: Colors.white,
                      size: 20,
                    ),
                  ),
                ),
              )
            : const SizedBox.shrink(),
      ),
    ],
  );
}

/// 音频模式下的画面占位
///
/// 音频模式会关闭视频解码（mpv `vid=no`），画面不再刷新：
/// - 桌面端：不抓帧、不显示最后一帧，直接铺不透明黑底 + 音频模式提示。
///   桌面端音频模式下视频轨道仍在解码（见
///   [LiveRoomController.keepVideoTrackInAudioMode]），离开窗口是为了省
///   弹幕/聊天/界面重绘的开销，而不是省解码，所以这里只需要把画面盖住，
///   绝不显示静帧：静帧会在恢复瞬间与新画面打架，也会掩盖真实渲染状态。
/// - 抓不到静帧（移动端 / 未出帧）：退回黑底 + 图标 + 房间信息提示，
///   说明当前是"只听声音"，避免误以为卡住。
Widget buildAudioModeBackdrop(LiveRoomController controller) {
  if (controller.keepVideoTrackInAudioMode) {
    return Positioned.fill(
      child: Obx(() {
        if (!controller.audioMode.value) {
          return const SizedBox.shrink();
        }
        return IgnorePointer(
          child: ColoredBox(
            color: Colors.black,
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Remix.music_2_line,
                    size: 44,
                    color: Colors.white24,
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    "音频模式 · 仅播放声音",
                    style: TextStyle(color: Colors.white54, fontSize: 13),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    controller.detail.value?.title ?? "",
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Colors.white24,
                      fontSize: 11,
                    ),
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    "窗口回到前台自动恢复画面",
                    style: TextStyle(color: Colors.white24, fontSize: 10),
                  ),
                ],
              ),
            ),
          ),
        );
      }),
    );
  }
  return Positioned.fill(
    child: Obx(
      () {
        // 只有「音频模式中」和「退出音频模式后的短暂过渡期」才允许绘制静帧。
        // 其余时间出现静帧都是脏数据（会把实时画面整块盖住，表现为白/静态层），
        // 单独记一次日志方便定位。
        var frame = controller.frozenFrameVisible
            ? controller.frozenFrame.value
            : null;
        if (frame == null && controller.frozenFrame.value != null) {
          controller.noteStaleFramePainted();
        }
        if (frame != null) {
          // 跟随「画面缩放」设置，避免静帧与正常画面尺寸不一致
          var scaleMode = AppSettingsController.instance.scaleMode.value;
          var fit = scaleMode == 1
              ? BoxFit.fill
              : scaleMode == 2
                  ? BoxFit.cover
                  : BoxFit.contain;
          return Stack(
            fit: StackFit.expand,
            children: [
              const ColoredBox(color: Colors.black),
              Image.memory(
                frame,
                fit: fit,
                gaplessPlayback: true,
                // 只是定格画面，不需要高质量重采样
                filterQuality: FilterQuality.low,
              ),
              if (controller.audioMode.value)
                Positioned(
                  left: 12,
                  bottom: 12,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black54,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Remix.music_2_line,
                          size: 14,
                          color: Colors.white70,
                        ),
                        SizedBox(width: 4),
                        Text(
                          "音频模式 · 仅播放声音",
                          style: TextStyle(color: Colors.white70, fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          );
        }
        if (!controller.audioMode.value) {
          return const SizedBox.shrink();
        }
        return Container(
          color: Colors.black,
          alignment: Alignment.center,
          child: Padding(
            padding: AppStyle.edgeInsetsA24,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Remix.music_2_line,
                  size: 56,
                  color: Colors.white70,
                ),
                AppStyle.vGap12,
                const Text(
                  "音频模式",
                  style: TextStyle(color: Colors.white, fontSize: 16),
                ),
                AppStyle.vGap4,
                Text(
                  "${controller.detail.value?.userName ?? ""}："
                  "${controller.detail.value?.title ?? ""}",
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Colors.white54,
                    fontSize: 12,
                  ),
                ),
                AppStyle.vGap4,
                const Text(
                  "已暂停画面解码，仅播放声音",
                  style: TextStyle(color: Colors.white38, fontSize: 12),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

/// 音频模式开关按钮（仅移动端显示）
Widget buildAudioModeButton(LiveRoomController controller) {
  return Visibility(
    visible: Platform.isAndroid || Platform.isIOS,
    child: Obx(
      () => IconButton(
        tooltip: controller.audioMode.value ? "退出音频模式" : "音频模式",
        onPressed: () {
          controller.toggleAudioMode();
        },
        icon: Icon(
          controller.audioMode.value ? Remix.music_2_fill : Remix.music_2_line,
          color: Colors.white,
        ),
      ),
    ),
  );
}

/// 播放器排障 HUD：仅在开启「设置 - 其他 - 日志记录」时显示
///
/// 全屏白层 / 双击失效这类问题必须先确认「当时的真实状态」：
/// F=系统全屏 W=窗口全屏 A=音频模式 V=视频轨道 S=静帧大小 M=手动音频模式
/// D=解码尺寸 T=纹理是否有效 R=原生上报的纹理绘制尺寸。
/// 白屏时如果 R 与 D 不一致（或为 0x0 / 1x1），就是纹理被重建坏了。
Widget buildPlayerDebugHud(LiveRoomController controller) {
  return Obx(() {
    if (!AppSettingsController.instance.logEnable.value) {
      return const SizedBox.shrink();
    }
    return Positioned(
      left: 8,
      top: 8,
      child: IgnorePointer(
        child: AnimatedBuilder(
          animation: Listenable.merge([
            controller.videoController.id,
            controller.videoController.rect,
          ]),
          builder: (_, __) {
            final textureId = controller.videoController.id.value;
            final rect = controller.videoController.rect.value;
            final decodeWidth = controller.player.state.width;
            final decodeHeight = controller.player.state.height;
            // 静帧大小要精确到字节：空白帧的 JPEG 只有 1~3KB，
            // 用 K 取整会显示成 0K，和「没有静帧」完全分不清（排查时误导过一次）
            final frameBytes = controller.frozenFrame.value?.length;
            final frameLabel = frameBytes == null
                ? "-"
                : (frameBytes < 1024 ? "${frameBytes}B" : "${frameBytes ~/ 1024}K");
            final text = 'F${controller.fullScreenState.value ? 1 : 0}'
                ' W${controller.windowFullScreenState.value ? 1 : 0}'
                ' A${controller.audioMode.value ? 1 : 0}'
                ' V${controller.videoTrackEnabledState ? 1 : 0}'
                ' S$frameLabel'
                ' ${controller.audioModeManual ? "M" : "-"}'
                ' D${decodeWidth ?? "-"}x${decodeHeight ?? "-"}'
                ' T${textureId == null ? "-" : "ok"}'
                ' R${rect == null ? "-" : "${rect.width.toInt()}x${rect.height.toInt()}"}';
            return Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
              decoration: BoxDecoration(
                color: Colors.red.withAlpha(160),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                text,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 11,
                ),
              ),
            );
          },
        ),
      ),
    );
  });
}

Widget playerControls(
  VideoState videoState,
  LiveRoomController controller,
) {
  final isDesktop = !Platform.isAndroid && !Platform.isIOS;
  final mediaQuery = MediaQuery.of(videoState.context);
  // 控件栏显示时，顶部/底部那两条区域是按钮区：那里的双击交给按钮自己，
  // 不再当成「双击视频区切全屏」，避免双击控件栏按钮时顺带切了全屏
  final controlBarTop = 48 + mediaQuery.padding.top;
  final controlBarBottom =
      mediaQuery.size.height - 80 - mediaQuery.padding.bottom;
  // 桌面端：鼠标在播放器任意位置移动（包括控件栏本身）都显示控件栏，
  // 覆盖默认播放、系统全屏、窗口全屏三种模式
  return Listener(
    // 左键拖动调音量 / 双击切全屏 / 右键切窗口全屏，统一在最外层处理，
    // 避免被浮层拦截。双击在 controller 里按原始指针自己判（不走手势竞技场），
    // 因为播放器上叠了弹幕画布、透明手势层等多层命中区，双击识别器经常被挤掉。
    onPointerDown: (event) {
      if (!isDesktop) {
        return;
      }
      final y = event.position.dy;
      final inControlBar = controller.showControlsState.value &&
          (y < controlBarTop || y > controlBarBottom);
      controller.onDesktopPointerDown(
        event.buttons,
        event.position,
        allowDoubleClick: !inControlBar,
      );
    },
    onPointerMove: (event) {
      // 左键按住拖动：调节音量
      if (isDesktop && event.buttons & kPrimaryButton != 0) {
        controller.onDesktopVolumeDragMove(event.position.dy);
      }
    },
    onPointerUp: (event) {
      if (isDesktop) {
        controller.onDesktopVolumeDragEnd();
      }
    },
    onPointerCancel: (event) {
      if (isDesktop) {
        controller.onDesktopVolumeDragEnd();
      }
    },
    onPointerSignal: (event) {
      // 桌面端滚轮调节内部音量
      if (isDesktop && event is PointerScrollEvent) {
        controller.onDesktopWheel(event.scrollDelta.dy);
      }
    },
    child: MouseRegion(
      onHover: controller.onHover,
      child: Obx(() {
        if (controller.isFullScreenUI) {
          return buildFullControls(
            videoState,
            controller,
          );
        }
        return buildControls(
          videoState.context.orientation == Orientation.portrait,
          videoState,
          controller,
        );
      }),
    ),
  );
}

Widget buildFullControls(
  VideoState videoState,
  LiveRoomController controller,
) {
  var padding = MediaQuery.of(videoState.context).padding;
  final isMobile = Platform.isAndroid || Platform.isIOS;
  return Stack(
      children: [
        Container(),
        buildAudioModeBackdrop(controller),
        buildDanmuView(videoState, controller),

        Center(
          child: // 中间
              StreamBuilder(
            stream: videoState.widget.controller.player.stream.buffering,
            initialData: videoState.widget.controller.player.state.buffering,
            builder: (_, s) => Visibility(
              visible: s.data ?? false,
              child: const Center(
                child: CircularProgressIndicator(),
              ),
            ),
          ),
        ),
        Positioned.fill(
          child: GestureDetector(
            onTap: controller.onTap,
            // 桌面端双击由最外层 Listener 按原始指针识别（见
            // PlayerGestureControlMixin.onDesktopPointerDown）：
            // 这里再挂一个双击识别器会和它重复触发，也容易被浮层挤掉。
            onDoubleTapDown: isMobile ? controller.onDoubleTap : null,
            // 右键由 playerControls 外层 Listener 统一处理
            // 竖向拖动（调亮度/音量）只属于移动端。桌面端挂着它会让
            // 鼠标 1 像素的抖动就把双击判定抢走（鼠标 pan 阈值只有 1px），
            // 表现就是「全屏时双击没反应、只有任务栏闪一下」。
            onVerticalDragStart:
                isMobile ? controller.onVerticalDragStart : null,
            onVerticalDragUpdate:
                isMobile ? controller.onVerticalDragUpdate : null,
            onVerticalDragEnd: isMobile ? controller.onVerticalDragEnd : null,
            onLongPress: () {
              if (controller.lockControlsState.value) {
                return;
              }
              showFollowUser(controller);
            },
            child: MouseRegion(
              onHover: controller.onHover,
              child: Container(
                width: double.infinity,
                height: double.infinity,
                color: Colors.transparent,
                // child: Visibility(
                //   //拖拽区域
                //   visible: controller.smallWindowState.value,
                //   child: DragToMoveArea(
                //       child: Container(
                //     width: double.infinity,
                //     height: double.infinity,
                //     color: Colors.transparent,
                //   )),
                // ),
              ),
            ),
          ),
        ),

        // 移动端全屏且弹幕关闭时，下半区域的悬浮聊天
        Obx(
          () {
            if (!controller.canShowFloatingChat) {
              return const SizedBox.shrink();
            }
            final screenHeight = MediaQuery.sizeOf(videoState.context).height;
            final bottomInset = 80 + padding.bottom;
            final tapAreaHeight = screenHeight * 0.5 - bottomInset;
            return Positioned(
              left: 0,
              right: 0,
              bottom: bottomInset,
              height: tapAreaHeight > 0 ? tapAreaHeight : screenHeight * 0.3,
              child: GestureDetector(
                onTap: controller.toggleFloatingChat,
                child: Stack(
                  children: [
                    // 透明区域保证下半区域点击也能显示/隐藏悬浮聊天
                    Positioned.fill(
                      child: Container(color: Colors.transparent),
                    ),
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      height: screenHeight * 0.3,
                      // 常驻挂载，显隐只切换是否绘制：滚动位置得以保留，
                      // 重新出现时不会先闪一帧旧消息再跳到最新
                      child: Visibility(
                        visible: controller.floatingChatVisible.value,
                        maintainState: true,
                        maintainSize: true,
                        maintainAnimation: true,
                        child: _buildFloatingChatList(controller),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),

        // 顶部
        Obx(
          () => AnimatedPositioned(
            left: 0,
            right: 0,
            top: (controller.showControlsState.value &&
                    !controller.lockControlsState.value)
                ? 0
                : -(48 + padding.top),
            duration: const Duration(milliseconds: 200),
            child: buildPlayerTopBar(
              controller,
              padding,
              onBack: () => _exitPlayerWindowMode(controller),
            ),
          ),
        ),
        // 底部
        Obx(
          () => AnimatedPositioned(
            left: 0,
            right: 0,
            bottom: (controller.showControlsState.value &&
                    !controller.lockControlsState.value)
                ? 0
                : -(80 + padding.bottom),
            duration: const Duration(milliseconds: 200),
            child: Container(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.transparent,
                    Colors.black87,
                  ],
                ),
              ),
              padding: EdgeInsets.only(
                left: padding.left + 12,
                right: padding.right + 12,
                bottom: padding.bottom,
              ),
              child: Row(
                children: [
                  IconButton(
                    onPressed: () {
                      controller.refreshRoom();
                    },
                    icon: const Icon(
                      Remix.refresh_line,
                      color: Colors.white,
                    ),
                  ),
                  Offstage(
                    offstage: controller.showDanmakuState.value,
                    child: IconButton(
                      onPressed: controller.toggleDanmaku,
                      icon: const ImageIcon(
                        AssetImage('assets/icons/icon_danmaku_open.png'),
                        size: 24,
                        color: Colors.white,
                      ),
                    ),
                  ),
                  Offstage(
                    offstage: !controller.showDanmakuState.value,
                    child: IconButton(
                      onPressed: controller.toggleDanmaku,
                      icon: const ImageIcon(
                        AssetImage('assets/icons/icon_danmaku_close.png'),
                        size: 24,
                        color: Colors.white,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () {
                      showDanmakuSettings(controller);
                    },
                    icon: const ImageIcon(
                      AssetImage('assets/icons/icon_danmaku_setting.png'),
                      size: 24,
                      color: Colors.white,
                    ),
                  ),
                  // 移动端全屏底栏同样不显示播放时长
                  if (!isMobile)
                    Obx(
                      () => Padding(
                        padding: const EdgeInsets.only(left: 8.0),
                        child: Text(
                          controller.liveDuration.value,
                          style: const TextStyle(
                            fontSize: 14,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                  const Expanded(child: Center()),
                  Visibility(
                    visible: !Platform.isAndroid && !Platform.isIOS,
                    child: IconButton(
                      key: controller.volumeButtonKey,
                      onPressed: () {
                        controller
                            .showVolumeSlider(controller.volumeButtonKey.currentContext!);
                      },
                      icon: const Icon(
                        Icons.volume_down,
                        size: 24,
                        color: Colors.white,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () {
                      showQualitesInfo(controller);
                    },
                    child: Obx(
                      () => Text(
                        _displayQuality(controller),
                        style:
                            const TextStyle(color: Colors.white, fontSize: 15),
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () {
                      showLinesInfo(controller);
                    },
                    child: Text(
                      controller.currentLineInfo.value,
                      style: const TextStyle(color: Colors.white, fontSize: 15),
                    ),
                  ),
                  Visibility(
                    visible: !Platform.isAndroid && !Platform.isIOS,
                    child: IconButton(
                      onPressed: controller.toggleWindowFullScreen,
                      tooltip: controller.windowFullScreenState.value
                          ? "退出窗口全屏"
                          : "窗口全屏",
                      icon: Icon(
                        controller.windowFullScreenState.value
                            ? Icons.fullscreen_exit
                            : Icons.fullscreen,
                        color: Colors.white,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => _exitPlayerWindowMode(controller),
                    icon: const Icon(
                      Remix.fullscreen_exit_fill,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),

        // 左侧锁定
        Obx(
          () => AnimatedPositioned(
            top: 0,
            bottom: 0,
            left: controller.showControlsState.value
                ? padding.left + 12
                : -(64 + padding.right),
            duration: const Duration(milliseconds: 200),
            child: buildLockButton(controller),
          ),
        ),
        Obx(
          () => Offstage(
            offstage: !controller.showGestureTip.value,
            child: Center(
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.grey.shade900,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  controller.gestureTipText.value,
                  style: const TextStyle(fontSize: 18, color: Colors.white),
                ),
              ),
            ),
          ),
        ),
        // 排障 HUD（仅开启日志记录时显示）
        buildPlayerDebugHud(controller),
      ],
  );
}

Widget buildLockButton(LiveRoomController controller) {
  return Center(
    child: InkWell(
      onTap: () {
        controller.setLockState();
      },
      child: Container(
        decoration: BoxDecoration(
          color: Colors.black45,
          borderRadius: AppStyle.radius8,
        ),
        width: 40,
        height: 40,
        child: Center(
          child: Icon(
            controller.lockControlsState.value
                ? Icons.lock_outline_rounded
                : Icons.lock_open_outlined,
            color: Colors.white,
            size: 20,
          ),
        ),
      ),
    ),
  );
}

Widget buildControls(
  bool isPortrait,
  VideoState videoState,
  LiveRoomController controller,
) {
  var padding = MediaQuery.of(videoState.context).padding;
  final isMobile = Platform.isAndroid || Platform.isIOS;
  return Stack(
    children: [
      Container(),
      buildAudioModeBackdrop(controller),
      buildDanmuView(videoState, controller),

      // 中间
      Center(
        child: StreamBuilder(
          stream: videoState.widget.controller.player.stream.buffering,
          initialData: videoState.widget.controller.player.state.buffering,
          builder: (_, s) => Visibility(
            visible: s.data ?? false,
            child: const Center(
              child: CircularProgressIndicator(),
            ),
          ),
        ),
      ),
      Positioned.fill(
        child: GestureDetector(
          onTap: controller.onTap,
          // 桌面端双击由最外层 Listener 按原始指针识别
          onDoubleTapDown: isMobile ? controller.onDoubleTap : null,
          // 右键由 playerControls 外层 Listener 统一处理
          // 竖向调节（亮度/音量）仅移动端：桌面端会抢走鼠标双击
          onVerticalDragStart:
              isMobile ? controller.onVerticalDragStart : null,
          onVerticalDragUpdate:
              isMobile ? controller.onVerticalDragUpdate : null,
          onVerticalDragEnd: isMobile ? controller.onVerticalDragEnd : null,
          //onLongPress: controller.showDebugInfo,
          child: MouseRegion(
            onEnter: controller.onEnter,
            onHover: controller.onHover,
            child: Container(
              width: double.infinity,
              height: double.infinity,
              color: Colors.transparent,
            ),
          ),
        ),
      ),
      // 顶部控制栏（非全屏）：与全屏/窗口全屏共用同一套栏
      Obx(
        () => AnimatedPositioned(
          left: 0,
          right: 0,
          top: controller.showControlsState.value ? 0 : -(48 + padding.top),
          duration: const Duration(milliseconds: 200),
          child: buildPlayerTopBar(
            controller,
            padding,
            onBack: () => Get.back(),
          ),
        ),
      ),
      Obx(
        () => AnimatedPositioned(
          left: 0,
          right: 0,
          bottom: controller.showControlsState.value ? 0 : -48,
          duration: const Duration(milliseconds: 200),
          child: Container(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Colors.transparent,
                  Colors.black87,
                ],
              ),
            ),
            child: Row(
              children: [
                IconButton(
                  onPressed: () {
                    controller.refreshRoom();
                  },
                  icon: const Icon(
                    Remix.refresh_line,
                    color: Colors.white,
                  ),
                ),
                Offstage(
                  offstage: controller.showDanmakuState.value,
                  child: IconButton(
                    onPressed: controller.toggleDanmaku,
                    icon: const ImageIcon(
                      AssetImage('assets/icons/icon_danmaku_open.png'),
                      size: 24,
                      color: Colors.white,
                    ),
                  ),
                ),
                Offstage(
                  offstage: !controller.showDanmakuState.value,
                  child: IconButton(
                    onPressed: controller.toggleDanmaku,
                    icon: const ImageIcon(
                      AssetImage('assets/icons/icon_danmaku_close.png'),
                      size: 24,
                      color: Colors.white,
                    ),
                  ),
                ),
                IconButton(
                  onPressed: () {
                    controller.showDanmuSettingsSheet();
                  },
                  icon: const ImageIcon(
                    AssetImage('assets/icons/icon_danmaku_setting.png'),
                    size: 24,
                    color: Colors.white,
                  ),
                ),
                // 移动端底栏不显示播放时长，改为展示清晰度/线路切换入口
                if (!isMobile)
                  Obx(
                    () => Padding(
                      padding: const EdgeInsets.only(left: 8.0),
                      child: Text(
                        controller.liveDuration.value,
                        style:
                            const TextStyle(fontSize: 14, color: Colors.white),
                      ),
                    ),
                  ),
                const Expanded(child: Center()),
                Visibility(
                  visible: !Platform.isAndroid && !Platform.isIOS,
                  child: IconButton(
                    key: controller.volumeButtonKey,
                    onPressed: () {
                      controller.showVolumeSlider(
                        controller.volumeButtonKey.currentContext!,
                      );
                    },
                    icon: const Icon(
                      Icons.volume_down,
                      size: 24,
                      color: Colors.white,
                    ),
                  ),
                ),
                Offstage(
                  offstage: isPortrait && !isMobile,
                  child: TextButton(
                    onPressed: () {
                      controller.showQualitySheet();
                    },
                    child: Obx(
                      () => Text(
                        _displayQuality(controller),
                        style:
                            const TextStyle(color: Colors.white, fontSize: 15),
                      ),
                    ),
                  ),
                ),
                Offstage(
                  offstage: isPortrait && !isMobile,
                  child: TextButton(
                    onPressed: () {
                      controller.showPlayUrlsSheet();
                    },
                    child: Text(
                      controller.currentLineInfo.value,
                      style: const TextStyle(color: Colors.white, fontSize: 15),
                    ),
                  ),
                ),
                Visibility(
                  visible: !Platform.isAndroid && !Platform.isIOS,
                  child: IconButton(
                    onPressed: () {
                      controller.enterSmallWindow();
                    },
                    icon: const Icon(
                      Icons.picture_in_picture,
                      color: Colors.white,
                      size: 24,
                    ),
                  ),
                ),
                // 窗口全屏：仅视频铺满窗口客户区（全屏按钮左侧）
                Visibility(
                  visible: !Platform.isAndroid && !Platform.isIOS,
                  child: Obx(
                    () => IconButton(
                      onPressed: controller.toggleWindowFullScreen,
                      tooltip: controller.windowFullScreenState.value
                          ? "退出窗口全屏"
                          : "窗口全屏",
                      icon: Icon(
                        controller.windowFullScreenState.value
                            ? Icons.fullscreen_exit
                            : Icons.fullscreen,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
                IconButton(
                  onPressed: () {
                    controller.enterFullScreen();
                  },
                  icon: const Icon(
                    Remix.fullscreen_line,
                    color: Colors.white,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      Obx(
        () => Offstage(
          offstage: !controller.showGestureTip.value,
          child: Center(
            child: Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.grey.shade900,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                controller.gestureTipText.value,
                style: const TextStyle(fontSize: 18, color: Colors.white),
              ),
            ),
          ),
        ),
      ),
      // 排障 HUD（仅开启日志记录时显示）
      buildPlayerDebugHud(controller),
    ],
  );
}

Widget buildDanmuView(VideoState videoState, LiveRoomController controller) {
  var padding = MediaQuery.of(videoState.context).padding;
  controller.danmakuView ??= DanmakuScreen(
    key: controller.globalDanmuKey,
    createdController: controller.initDanmakuController,
    option: DanmakuOption(
      fontSize: AppSettingsController.instance.danmuSize.value,
      area: AppSettingsController.instance.danmuArea.value,
      duration: AppSettingsController.instance.danmuSpeed.value.toInt(),
      opacity: AppSettingsController.instance.danmuOpacity.value,
      //strokeWidth: AppSettingsController.instance.danmuStrokeWidth.value,
      fontWeight: AppSettingsController.instance.danmuFontWeight.value,
    ),
  );
  return Positioned.fill(
    top: padding.top,
    bottom: padding.bottom,
    child: Obx(
      () => TickerMode(
        // 音频模式 / 弹幕关闭时停掉画布动画时钟，避免每帧空转消耗 CPU / GPU
        enabled:
            controller.showDanmakuState.value && !controller.audioMode.value,
        child: Offstage(
          // 音频模式下停止弹幕画布的重绘
          offstage:
              !controller.showDanmakuState.value || controller.audioMode.value,
          child: Padding(
            padding: controller.fullScreenState.value
                ? EdgeInsets.only(
                    top: AppSettingsController.instance.danmuTopMargin.value,
                    bottom:
                        AppSettingsController.instance.danmuBottomMargin.value,
                  )
                : EdgeInsets.zero,
            child: controller.danmakuView!,
          ),
        ),
      ),
    ),
  );
}

void showLinesInfo(LiveRoomController controller) {
  if (controller.isVertical.value) {
    controller.showPlayUrlsSheet();
    return;
  }
  Utils.showRightDialog(
    title: "线路",
    useSystem: true,
    child: ListView.builder(
      padding: EdgeInsets.zero,
      itemCount: controller.playUrls.length,
      itemBuilder: (_, i) {
        return ListTile(
          selected: controller.currentLineIndex == i,
          title: Text.rich(
            TextSpan(
              text: "线路${i + 1}",
              children: [
                WidgetSpan(
                    child: Container(
                  decoration: BoxDecoration(
                    borderRadius: AppStyle.radius4,
                    border: Border.all(
                      color: Colors.grey,
                    ),
                  ),
                  padding: AppStyle.edgeInsetsH4,
                  margin: AppStyle.edgeInsetsL8,
                  child: Text(
                    controller.playUrls[i].contains(".flv") ? "FLV" : "HLS",
                    style: const TextStyle(
                      fontSize: 12,
                    ),
                  ),
                )),
              ],
            ),
            style: const TextStyle(fontSize: 14),
          ),
          minLeadingWidth: 16,
          onTap: () {
            Utils.hideRightDialog();
            //controller.currentLineIndex = i;
            //controller.setPlayer();
            controller.changePlayLine(i);
          },
        );
      },
    ),
  );
}

void showQualitesInfo(LiveRoomController controller) {
  if (controller.isVertical.value) {
    controller.showQualitySheet();
    return;
  }
  Utils.showRightDialog(
    title: "清晰度",
    useSystem: true,
    child: ListView.builder(
      padding: EdgeInsets.zero,
      itemCount: controller.qualites.length,
      itemBuilder: (_, i) {
        var item = controller.qualites[i];
        return ListTile(
          selected: controller.currentQuality == i,
          title: Text(
            item.quality,
            style: const TextStyle(fontSize: 14),
          ),
          minLeadingWidth: 16,
          onTap: () {
            Utils.hideRightDialog();
            controller.currentQuality = i;
            controller.getPlayUrl();
          },
        );
      },
    ),
  );
}

void showDanmakuSettings(LiveRoomController controller) {
  if (controller.isVertical.value) {
    controller.showDanmuSettingsSheet();
    return;
  }
  Utils.showRightDialog(
    title: "弹幕设置",
    width: 400,
    useSystem: true,
    child: ListView(
      padding: AppStyle.edgeInsetsA12,
      children: [
        DanmuSettingsView(
          danmakuController: controller.danmakuController,
        ),
      ],
    ),
  );
}

void showPlayerSettings(LiveRoomController controller) {
  if (controller.isVertical.value) {
    controller.showPlayerSettingsSheet();
    return;
  }
  Utils.showRightDialog(
    title: "设置",
    width: 320,
    useSystem: true,
    child: Obx(
      () => RadioGroup(
        groupValue: AppSettingsController.instance.scaleMode.value,
        onChanged: (e) {
          AppSettingsController.instance.setScaleMode(e ?? 0);
          controller.updateScaleMode();
        },
        child: ListView(
          padding: AppStyle.edgeInsetsV12,
          children: [
            Padding(
              padding: AppStyle.edgeInsetsH16,
              child: Text(
                "画面尺寸",
                style: Get.textTheme.titleMedium,
              ),
            ),
            const RadioListTile(
              value: 0,
              contentPadding: AppStyle.edgeInsetsH4,
              title: Text("等比缩放"),
              visualDensity: VisualDensity.compact,
            ),
            const RadioListTile(
              value: 1,
              contentPadding: AppStyle.edgeInsetsH4,
              title: Text("拉伸"),
              visualDensity: VisualDensity.compact,
            ),
            const RadioListTile(
              value: 2,
              contentPadding: AppStyle.edgeInsetsH4,
              title: Text("铺满"),
              visualDensity: VisualDensity.compact,
            ),
            const RadioListTile(
              value: 3,
              contentPadding: AppStyle.edgeInsetsH4,
              title: Text("16:9"),
              visualDensity: VisualDensity.compact,
            ),
            const RadioListTile(
              value: 4,
              contentPadding: AppStyle.edgeInsetsH4,
              title: Text("4:3"),
              visualDensity: VisualDensity.compact,
            ),
          ],
        ),
      ),
    ),
  );
}

void showFollowUser(LiveRoomController controller) {
  if (controller.isVertical.value) {
    controller.showFollowUserSheet();
    return;
  }

  Utils.showRightDialog(
    title: "关注列表",
    width: 400,
    useSystem: true,
    child: Obx(
      () => Stack(
        children: [
          RefreshIndicator(
            onRefresh: FollowService.instance.loadData,
            child: ListView.builder(
              itemCount: FollowService.instance.liveList.length,
              itemBuilder: (_, i) {
                var item = FollowService.instance.liveList[i];
                return Obx(
                  () => FollowUserItem(
                    item: item,
                    playing: controller.rxSite.value.id == item.siteId &&
                        controller.rxRoomId.value == item.roomId,
                    onTap: () {
                      Utils.hideRightDialog();
                      controller.resetRoom(
                        Sites.allSites[item.siteId]!,
                        item.roomId,
                      );
                    },
                  ),
                );
              },
            ),
          ),
          if (Platform.isLinux || Platform.isWindows || Platform.isMacOS)
            Positioned(
              right: 12,
              bottom: 12,
              child: Obx(
                () => DesktopRefreshButton(
                  refreshing: FollowService.instance.updating.value,
                  onPressed: FollowService.instance.loadData,
                ),
              ),
            ),
        ],
      ),
    ),
  );
}
