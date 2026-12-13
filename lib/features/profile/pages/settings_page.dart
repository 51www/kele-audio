import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../../app/theme/app_tokens.dart';
import '../../../app/theme/theme_controller.dart';
import '../../../app/widgets/common.dart';
import '../../../app/widgets/theme_preset_picker.dart';
import '../../../core/services/backup/backup_delivery.dart';
import '../../../core/services/backup/backup_pick.dart';
import '../../../core/services/backup/backup_service.dart';
import '../../../core/services/bili_account_service.dart';
import 'tts_settings_section.dart';
import 'version_update_section.dart';

/// 设置页（PRD §5.6.4，M5 接线）。
///
/// - 儿童模式：开关入口收拢到这里（原发现页顶部开关已移除），
///   开启直接生效（自动套儿童默认主题），关闭走二次确认防误触；
/// - 主题：单一槽位三套皮肤（默认主题1，儿童模式默认主题5，立即生效 + 重启保留）；
/// - 默认音质 / 默认播放模式：接入 M2 播放参数（同一套 PlayerPrefs key，
///   播放页临时切换与这里共享持久化）；后台自动播放下一章固定开启，不再暴露开关；
/// - 高级设置：发现页「编辑精选」行显隐 + 分类显隐（「推荐」固定显示）；
/// - 账号绑定：B 站扫码登录（绑定/解绑 + 资料展示，绑定后解锁高音质音源）；
/// - 数据备份：本机数据打包导出（可选密码加密）/ 从备份文件还原，
///   用于换机、重装后的数据迁移（云端数据不参与迁移）。
class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final theme = context.watch<ThemeController>();
    final account = context.watch<BiliAccountService>();
    final backup = context.watch<BackupService>();

    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          tokens.spaceMd,
          tokens.spaceSm,
          tokens.spaceMd,
          tokens.spaceLg,
        ),
        children: [
          _SectionCard(
            icon: Icons.child_care_rounded,
            title: '儿童模式',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('开启儿童模式'),
                  subtitle: const Text('展示儿童分类并套用儿童主题'),
                  value: theme.children,
                  onChanged: (v) => _toggleKids(context, theme.children),
                ),
                Text(
                  theme.children
                      ? '儿童模式已开启：发现页只保留儿童分类，搜索入口收起。'
                      : '开启后内容按儿童白名单过滤，不做操作限制。',
                  style: tokens.captionStyle,
                ),
              ],
            ),
          ),
          SizedBox(height: tokens.spaceMd),
          _SectionCard(
            icon: Icons.palette_outlined,
            title: '外观',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ThemePresetPicker(
                  selected: theme.preset,
                  onSelected: theme.setPreset,
                ),
              ],
            ),
          ),
          SizedBox(height: tokens.spaceMd),
          _SectionCard(
            icon: Icons.link_rounded,
            title: '账号绑定',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _BindingRow(
                  icon: Icons.smart_display_outlined,
                  title: 'B 站账号',
                  subtitle: '绑定解锁 192K，大会员解锁 Hi-Res',
                  status: account.bound
                      ? (account.isVip ? '已绑定·大会员' : '已绑定')
                      : '未绑定',
                  bound: account.bound,
                  onTap: () => context.push('/profile/bili-account'),
                ),
              ],
            ),
          ),
          SizedBox(height: tokens.spaceMd),
          _SectionCard(
            icon: Icons.headphones_rounded,
            title: '本地书 · 听书',
            child: const TtsSettingsSection(),
          ),
          SizedBox(height: tokens.spaceMd),
          _SectionCard(
            icon: Icons.backup_outlined,
            title: '数据备份',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '把设置、书架、历史与进度、统计打包成备份文件，'
                  '用于换机 / 重装后的数据迁移；云端数据不参与迁移。',
                  style: tokens.captionStyle,
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  children: [
                    FilledButton.tonalIcon(
                      onPressed:
                          backup.busy ? null : () => _exportBackup(context),
                      icon: const Icon(Icons.file_upload_outlined, size: 18),
                      label: const Text('导出备份'),
                    ),
                    FilledButton.tonalIcon(
                      onPressed:
                          backup.busy ? null : () => _importBackup(context),
                      icon: const Icon(Icons.file_download_outlined, size: 18),
                      label: const Text('导入备份'),
                    ),
                  ],
                ),
                if (backup.busy) ...[
                  const SizedBox(height: 12),
                  const Center(child: LinearProgressIndicator()),
                ],
              ],
            ),
          ),
          SizedBox(height: tokens.spaceMd),
          _SectionCard(
            icon: Icons.system_update_alt_rounded,
            title: '版本与更新',
            child: const VersionUpdateSection(),
          ),
        ],
      ),
    );
  }

  // -------------------------------------------------------------- 数据备份

  /// 导出：弹窗设密码（留空=明文）→ 生成文件 → 平台交付
  /// （Web 下载 / 移动端分享面板 / 桌面另存为）。
  Future<void> _exportBackup(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    final service = context.read<BackupService>();
    final password = await _askExportPassword(context);
    if (password == null) return; // 用户取消

    try {
      final bytes = await service.buildBackup(
        password: password.isEmpty ? null : password,
      );
      final delivered = await deliverBackupFile(
        suggestedBackupFileName(DateTime.now()),
        bytes,
      );
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          content: Text(delivered ? '备份已导出' : '已取消导出'),
        ));
    } on UnsupportedError {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('当前平台不支持导出备份文件')));
    } catch (e) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('导出失败：$e')));
    }
  }

  /// 导入：选文件 → 解析校验（加密文件弹密码框重试）→ 逐项确认覆盖 →
  /// 确认后整批写回并即时生效。任一步取消/失败本机数据不变。
  Future<void> _importBackup(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    final service = context.read<BackupService>();
    final bytes = await pickBackupFile();
    if (bytes == null) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('已取消导入')));
      return;
    }

    StagedImport staged;
    String? password;
    while (true) {
      try {
        staged = await service.parseImport(bytes, password: password);
        break;
      } on BackupFailure catch (f) {
        final wantsPassword = f.kind == BackupFailureKind.needsPassword ||
            f.kind == BackupFailureKind.wrongPassword;
        if (!wantsPassword || !context.mounted) {
          messenger
            ..hideCurrentSnackBar()
            ..showSnackBar(SnackBar(
              content: Text(wantsPassword ? '已取消导入' : f.message),
            ));
          return;
        }
        final retry = await _askImportPassword(
          context,
          firstAttempt: f.kind == BackupFailureKind.needsPassword,
        );
        if (retry == null) {
          messenger
            ..hideCurrentSnackBar()
            ..showSnackBar(const SnackBar(content: Text('已取消导入')));
          return;
        }
        password = retry;
      } catch (e) {
        messenger
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text('导入失败：$e')));
        return;
      }
    }

    if (staged.entries.isEmpty) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(content: Text('备份文件里没有可导入的数据')),
        );
      return;
    }
    if (!context.mounted) return;

    final ok = await _confirmImport(context, staged);
    if (ok != true) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('已取消导入')));
      return;
    }

    try {
      await service.applyImport(staged);
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('还原完成，已生效')));
    } catch (e) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('还原失败：$e')));
    }
  }

  /// 导出密码弹窗：返回 null=取消，空串=明文导出。
  Future<String?> _askExportPassword(BuildContext context) async {
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('导出备份'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: controller,
              obscureText: true,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: '加密密码（可选）',
                hintText: '留空则导出明文备份',
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '设置密码后，还原时需要输入同一密码。请牢记密码：'
              '密码丢失将无法恢复备份内容。',
              style: Theme.of(dialogContext).textTheme.bodySmall,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(controller.text),
            child: const Text('导出'),
          ),
        ],
      ),
    );
  }

  /// 导入密码弹窗（加密备份）：null=取消；[firstAttempt]=false 时提示密码错误。
  Future<String?> _askImportPassword(
    BuildContext context, {
    required bool firstAttempt,
  }) {
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(firstAttempt ? '备份已加密' : '密码错误或文件已损坏'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(firstAttempt ? '请输入导出时设置的密码：' : '请重新输入密码：'),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              obscureText: true,
              autofocus: true,
              onSubmitted: (v) =>
                  Navigator.of(dialogContext).pop(controller.text),
              decoration: const InputDecoration(labelText: '密码'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(controller.text),
            child: const Text('确定'),
          ),
        ],
      ),
    );
  }

  /// 「将被覆盖的数据」确认框（中文 label 逐项列出）。
  Future<bool?> _confirmImport(BuildContext context, StagedImport staged) {
    final meta = <String>[
      if (staged.createdAt != null)
        '备份时间：${staged.createdAt!.toIso8601String().replaceAll(RegExp(r'\.\d+'), '')}',
      if (staged.appVersion.isNotEmpty) '导出版本：${staged.appVersion}',
      if (staged.encrypted) '已通过密码校验',
    ];
    return showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('导入备份？'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (meta.isNotEmpty) ...[
                Text(meta.join('\n'),
                    style: Theme.of(dialogContext).textTheme.bodySmall),
                const SizedBox(height: 8),
              ],
              const Text('以下本机数据将被覆盖：'),
              const SizedBox(height: 8),
              for (final e in staged.entries)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('• '),
                      Expanded(child: Text(e.label)),
                      Text(
                        e.detail,
                        style: Theme.of(dialogContext).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 8),
              Text(
                '其余数据保持不变。覆盖后不可撤销，请确认继续。',
                style: Theme.of(dialogContext).textTheme.bodySmall,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('确认覆盖'),
          ),
        ],
      ),
    );
  }

  /// 高级设置里可控制显隐的分类：成人分类去掉固定显示的「推荐」。
  /// 儿童模式开关（原发现页顶部入口迁入）：开启直接切，
  /// 关闭走二次确认弹层防误触（ThemeController.setChildren 约定）。
  Future<void> _toggleKids(BuildContext context, bool current) async {
    if (current) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('退出儿童模式？'),
          content: const Text('退出后将恢复成人分类与常规内容，主题保持当前选择。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('退出'),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }
    if (!context.mounted) return;
    await context.read<ThemeController>().setChildren(!current);
  }

}

/// 账号绑定入口行：图标 + 标题/副标题 + 绑定状态，点击进入对应绑定页。
class _BindingRow extends StatelessWidget {
  const _BindingRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.status,
    required this.onTap,
    this.bound = false,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final String status;
  final bool bound;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(tokens.radiusMd),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          children: [
            Icon(icon, size: 20, color: scheme.onSurfaceVariant),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: tokens.bodyStyle),
                  const SizedBox(height: 2),
                  Text(subtitle, style: tokens.captionStyle),
                ],
              ),
            ),
            Text(
              status,
              style: tokens.captionStyle.copyWith(
                color: bound ? scheme.primary : null,
              ),
            ),
            const SizedBox(width: 4),
            Icon(Icons.chevron_right_rounded, color: tokens.onHairline),
          ],
        ),
      ),
    );
  }
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({
    required this.icon,
    required this.title,
    required this.child,
  });

  final IconData icon;
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    return KeleCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 18, color: scheme.primary),
              const SizedBox(width: 8),
              Expanded(child: Text(title, style: tokens.sectionStyle)),
            ],
          ),
          const SizedBox(height: 12),
          child,
        ],
      ),
    );
  }
}
