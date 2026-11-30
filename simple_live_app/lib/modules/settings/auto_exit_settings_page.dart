import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/app_style.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/app/utils.dart';

class AutoExitSettingsPage extends GetView<AppSettingsController> {
  const AutoExitSettingsPage({Key? key}) : super(key: key);

  static const List<int> _presetMinutes = [15, 30, 45, 60];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text("定时关闭"),
      ),
      body: ListView(
        padding: AppStyle.edgeInsetsA12,
        children: [
          _buildDurationTile(0),
          ..._presetMinutes.map(_buildDurationTile),
          _buildDurationTile(-1),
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
      ),
    );
  }

  Widget _buildDurationTile(int minutes) {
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
              setTimer(Get.context!);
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
