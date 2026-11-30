import 'dart:io';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:remixicon/remixicon.dart';
import 'package:simple_live_app/app/app_style.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/app/utils.dart';

/// 底部弹出的「定时关闭」面板
///
/// 参考主页「更多分类」弹框：桌面端宽 80% / 移动端满宽，高度 70%，
/// 顶部圆角，从底部向上弹出。播放页顶栏「更多 → 定时关闭」直接用它，
/// 不再跳转到二级页面。
Future<void> showAutoExitSheet(BuildContext context) async {
  var size = MediaQuery.sizeOf(context);
  var width =
      Platform.isAndroid || Platform.isIOS ? size.width : size.width * 0.8;
  var height = size.height * 0.7;
  await showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Theme.of(context).colorScheme.surface,
    constraints: BoxConstraints(
      minWidth: width,
      maxWidth: width,
    ),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
    ),
    builder: (_) => SizedBox(
      width: width,
      height: height,
      child: Column(
        children: [
          ListTile(
            contentPadding: const EdgeInsets.only(left: 16),
            title: const Text("定时关闭"),
            trailing: IconButton(
              onPressed: Get.back,
              icon: const Icon(Remix.close_line),
            ),
          ),
          const Divider(height: 1),
          const Expanded(
            child: _AutoExitSettingsBody(),
          ),
        ],
      ),
    ),
  );
}

class AutoExitSettingsPage extends GetView<AppSettingsController> {
  const AutoExitSettingsPage({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text("定时关闭"),
      ),
      body: const _AutoExitSettingsBody(),
    );
  }
}

/// 定时关闭的具体选项：页面与底部弹框共用
class _AutoExitSettingsBody extends StatelessWidget {
  const _AutoExitSettingsBody();

  static const List<int> _presetMinutes = [15, 30, 45, 60];

  AppSettingsController get controller => Get.find<AppSettingsController>();

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: AppStyle.edgeInsetsA12,
      children: [
        _buildDurationTile(context, 0),
        ..._presetMinutes.map((minutes) => _buildDurationTile(context, minutes)),
        _buildDurationTile(context, -1),
        const Divider(),
        Obx(
          () => SwitchListTile(
            title: const Text("额外等待视频播放完毕"),
            value: controller.autoExitWaitVideoEnd.value,
            onChanged: controller.setAutoExitWaitVideoEnd,
          ),
        ),
        AppStyle.vGap12,
        Row(
          children: [
            const Text("倒计时结束:"),
            AppStyle.hGap12,
            Obx(
              () => ChoiceChip(
                label: const Text("暂停视频"),
                selected: controller.autoExitAction.value == 0,
                onSelected: (_) => controller.setAutoExitAction(0),
              ),
            ),
            AppStyle.hGap12,
            Obx(
              () => ChoiceChip(
                label: const Text("退出APP"),
                selected: controller.autoExitAction.value == 1,
                onSelected: (_) => controller.setAutoExitAction(1),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildDurationTile(BuildContext context, int minutes) {
    return Obx(
      () {
        final selected = minutes == 0
            ? !controller.autoExitEnable.value
            : controller.autoExitEnable.value &&
                controller.autoExitDuration.value == minutes;
        return ListTile(
          title: Text(
            minutes == 0
                ? "禁用"
                : minutes == -1
                    ? "自定义"
                    : "$minutes分钟",
          ),
          trailing: selected
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (controller.autoExitRemaining.value > 0)
                      Text(
                        "倒计时: ${Utils.formatCountdown(controller.autoExitRemaining.value)}",
                        style: Get.textTheme.bodyMedium,
                      ),
                    const Icon(Icons.check, color: Colors.blue),
                  ],
                )
              : null,
          onTap: () {
            if (minutes == 0) {
              controller.clearAutoExit();
              return;
            }
            if (minutes == -1) {
              setTimer(context);
              return;
            }
            controller.startAutoExit(minutes);
          },
        );
      },
    );
  }

  void setTimer(BuildContext context) async {
    var value = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(
        hour: controller.autoExitDuration.value ~/ 60,
        minute: controller.autoExitDuration.value % 60,
      ),
      initialEntryMode: TimePickerEntryMode.inputOnly,
      builder: (_, child) {
        return MediaQuery(
          data: MediaQuery.of(context).copyWith(
            alwaysUse24HourFormat: true,
          ),
          child: child!,
        );
      },
    );
    if (value == null || (value.hour == 0 && value.minute == 0)) {
      return;
    }
    var duration = Duration(hours: value.hour, minutes: value.minute);
    controller.startAutoExit(duration.inMinutes);
  }
}
