import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../app/theme/app_tokens.dart';
import '../../../core/services/sync/webdav_sync_service.dart';

/// WebDAV 同步页（设置 → WebDAV 同步）。
///
/// 只对接**用户自有网盘**（坚果云 / Nextcloud 等标准 WebDAV），不经我们的
/// 服务端；凭据只存本机 KV，解绑不删云端文件。
///
/// Web 端浏览器直连会被 CORS 拦（坚果云等不带跨域头），所以入口只在
/// IO 平台出现，Web 打开本页只显示说明。
class WebdavPage extends StatefulWidget {
  const WebdavPage({super.key});

  @override
  State<WebdavPage> createState() => _WebdavPageState();
}

class _WebdavPageState extends State<WebdavPage> {
  late final TextEditingController _url;
  late final TextEditingController _username;
  late final TextEditingController _password;
  late final TextEditingController _dir;
  bool _testing = false;

  @override
  void initState() {
    super.initState();
    final service = context.read<WebdavSyncService>();
    _url = TextEditingController(text: service.serverUrl ?? '');
    _username = TextEditingController(text: service.username);
    _password = TextEditingController(
      text: service.kv.getString(WebdavSyncService.keyPassword) ?? '',
    );
    _dir = TextEditingController(text: service.dir);
  }

  @override
  void dispose() {
    _url.dispose();
    _username.dispose();
    _password.dispose();
    _dir.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final service = context.watch<WebdavSyncService>();
    final tokens = AppTokens.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('WebDAV 同步')),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          tokens.spaceMd,
          tokens.spaceSm,
          tokens.spaceMd,
          tokens.spaceLg,
        ),
        children: [
          _intro(tokens),
          SizedBox(height: tokens.spaceMd),
          if (kIsWeb)
            _card(
              tokens,
              child: Text(
                'Web 端浏览器无法直连 WebDAV（网盘不返回跨域头），'
                '请在 Android / 桌面客户端里使用同步。',
                style: tokens.captionStyle,
              ),
            )
          else if (!service.bound)
            _form(tokens, service)
          else
            _bound(tokens, service),
        ],
      ),
    );
  }

  // ------------------------------------------------------------------ 片段

  Widget _intro(AppTokens tokens) => _card(
        tokens,
        child: Text(
          '同步到你自己绑定的 WebDAV 网盘：设置、书架收藏、收听/阅读进度、'
          '统计与划线，以及全部本地书文件（EPUB / PDF）。'
          '两端都绑同一个目录即可互通；同一时刻以「较新的一端」整体覆盖，'
          '不做逐项合并。',
          style: tokens.captionStyle,
        ),
      );

  Widget _card(AppTokens tokens, {required Widget child}) => Card(
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(tokens.radiusLg),
        ),
        child: Padding(
          padding: EdgeInsets.all(tokens.spaceMd),
          child: child,
        ),
      );

  Widget _form(AppTokens tokens, WebdavSyncService service) => _card(
        tokens,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _url,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: '服务器地址',
                hintText: 'https://dav.jianguoyun.com/dav/',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _username,
              decoration: const InputDecoration(labelText: '用户名 / 邮箱'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _password,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: '密码 / 应用密码',
                helperText: '坚果云需在「安全选项」里生成应用密码',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _dir,
              decoration: InputDecoration(
                labelText: '同步目录',
                hintText: WebdavSyncService.defaultDir,
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                FilledButton.tonalIcon(
                  onPressed: _testing ? null : () => _test(service),
                  icon: const Icon(Icons.wifi_tethering_rounded, size: 18),
                  label: Text(_testing ? '测试中…' : '测试连接'),
                ),
                const SizedBox(width: 12),
                FilledButton.icon(
                  onPressed: () => _save(service),
                  icon: const Icon(Icons.check_rounded, size: 18),
                  label: const Text('保存'),
                ),
              ],
            ),
          ],
        ),
      );

  Widget _bound(AppTokens tokens, WebdavSyncService service) {
    final last = service.lastSyncAt;
    return Column(
      children: [
        _card(
          tokens,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                service.serverUrl ?? '',
                style: tokens.titleStyle,
              ),
              const SizedBox(height: 6),
              Text(
                '账号 ${service.username} · 目录 ${service.dir}',
                style: tokens.captionStyle,
              ),
              const SizedBox(height: 4),
              Text(
                last == null ? '尚未同步过' : '上次同步：${_fmt(last)}',
                style: tokens.captionStyle,
              ),
              const SizedBox(height: 16),
              if (service.busy) ...[
                const LinearProgressIndicator(),
                const SizedBox(height: 12),
              ],
              Wrap(
                spacing: 12,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: service.busy ? null : () => _run(service.syncNow),
                    icon: const Icon(Icons.sync_rounded, size: 18),
                    label: const Text('立即同步'),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: service.busy ? null : () => _run(service.upload),
                    icon: const Icon(Icons.cloud_upload_outlined, size: 18),
                    label: const Text('上传到云端'),
                  ),
                  FilledButton.tonalIcon(
                    onPressed:
                        service.busy ? null : () => _downloadWithConfirm(service),
                    icon: const Icon(Icons.cloud_download_outlined, size: 18),
                    label: const Text('从云端下载'),
                  ),
                ],
              ),
            ],
          ),
        ),
        SizedBox(height: tokens.spaceMd),
        _card(
          tokens,
          child: Column(
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('启动与后台自动同步'),
                subtitle: const Text(
                  '冷启动对比云端：本机有改动则上传，云端较新则下载；退到后台自动推送',
                ),
                value: service.autoSync,
                onChanged: service.setAutoSync,
              ),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: service.busy ? null : () => _unbind(service),
                  icon: const Icon(Icons.link_off_rounded, size: 18),
                  label: const Text('解绑（保留云端文件）'),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ------------------------------------------------------------------ 动作

  Future<void> _test(WebdavSyncService service) async {
    setState(() => _testing = true);
    final res = await service.testConnection(
      url: _url.text,
      username: _username.text,
      password: _password.text,
    );
    if (!mounted) return;
    setState(() => _testing = false);
    _toast(res.message);
  }

  Future<void> _save(WebdavSyncService service) async {
    final res = await service.bind(
      url: _url.text,
      username: _username.text,
      password: _password.text,
      dir: _dir.text,
    );
    _toast(res.message);
    if (res.ok) setState(() {});
  }

  Future<void> _run(Future<WebdavSyncResult> Function() action) async {
    final res = await action();
    _toast(res.message);
  }

  Future<void> _downloadWithConfirm(WebdavSyncService service) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('从云端下载'),
        content: const Text(
          '会用云端快照覆盖本机的设置、书架与进度，并补齐本机缺少的书籍文件。'
          '本机新增的数据不会自动合并到云端。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('覆盖本机'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _run(service.download);
  }

  Future<void> _unbind(WebdavSyncService service) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('解绑 WebDAV'),
        content: const Text('只清除本机保存的地址与密码，云端文件保留。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('解绑'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final res = await service.unbind();
    _toast(res.message);
    setState(() {});
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  static String _fmt(DateTime t) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)} '
        '${two(t.hour)}:${two(t.minute)}';
  }
}
