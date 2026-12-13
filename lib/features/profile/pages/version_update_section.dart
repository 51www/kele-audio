import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../../../app/theme/app_tokens.dart';
import '../../../core/services/system/download_notification.dart';
import '../../update/update_dialog.dart';
import '../../update/update_service.dart';

/// 版本与更新（设置页内嵌一节）。
///
/// 只保留升级能力：当前版本号 + 检查更新。文案与免责声明统一在「我的」页，
/// 这里不再重复（用户要求：不要写其他描述）。
///
/// Android 走完整闭环（检查 → 下载 → 安装）；Web / 其他平台不接检查逻辑，
/// 按钮置灰并提示前往发布页。
class VersionUpdateSection extends StatefulWidget {
  const VersionUpdateSection({super.key, this.fallbackVersion = '1.2.0'});

  /// PackageInfo 读取失败时的兜底版本号。
  final String fallbackVersion;

  @override
  State<VersionUpdateSection> createState() => _VersionUpdateSectionState();
}

class _VersionUpdateSectionState extends State<VersionUpdateSection> {
  late final bool _isAndroid;
  UpdateService? _service;
  late String _version = widget.fallbackVersion;

  /// 仅正式包（applicationId = com.kele.audio）开放检查更新；
  /// dev flavor 包名带 `.dev` 后缀，若保留入口会去下载正式 APK，签名不一致。
  bool _isProdBuild = true;

  @override
  void initState() {
    super.initState();
    _isAndroid = !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
    PackageInfo.fromPlatform().then((PackageInfo info) {
      if (!mounted) return;
      setState(() {
        _version = info.version;
        _isProdBuild = info.packageName == 'com.kele.audio';
      });
      if (_isAndroid && _isProdBuild && _service == null) {
        _service = UpdateService(
          notifier: DownloadNotification.showDownloadComplete,
        );
        _service!.init();
      }
    });
  }

  @override
  void dispose() {
    _service?.dispose();
    super.dispose();
  }

  Future<void> _onCheck() async {
    final UpdateService s = _service!;
    await s.check();
    if (!mounted) return;
    if (s.phase == UpdatePhase.available) {
      await showDialog<void>(
        context: context,
        builder: (_) => UpdateDialog(service: s),
      );
    } else if (s.phase == UpdatePhase.upToDate) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('已是最新版本')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    final supported = _isAndroid && _isProdBuild && _service != null;

    return Row(
      children: [
        Expanded(
          child: Text('v$_version', style: tokens.bodyStyle),
        ),
        if (supported)
          AnimatedBuilder(
            animation: _service!,
            builder: (BuildContext context, _) {
              final checking = _service!.phase == UpdatePhase.checking;
              final failed = _service!.phase == UpdatePhase.error;
              return FilledButton.tonalIcon(
                onPressed: checking ? null : _onCheck,
                icon: checking
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Icon(
                        failed
                            ? Icons.refresh_rounded
                            : Icons.system_update_alt_rounded,
                        size: 18,
                      ),
                label: Text(failed ? '重试' : '检查更新'),
              );
            },
          )
        else
          Text(
            '更新请前往发布页',
            style: tokens.captionStyle.copyWith(color: scheme.onSurfaceVariant),
          ),
      ],
    );
  }
}