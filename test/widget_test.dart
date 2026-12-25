import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:kele_audio/app/app.dart';
import 'package:kele_audio/app/theme/app_palette.dart';
import 'package:kele_audio/app/dev_flags.dart';
import 'package:kele_audio/app/di.dart';
import 'package:kele_audio/features/player/mini_player.dart';

/// M1 准出冒烟测试：三 Tab 状态保留、主题切换、路由、二级页返回。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// 每个 Tab 的页面都是 ListView：内容在视口外时先上滑让它进构建窗口，
  /// 找到后再 ensureVisible 把它滚进可视区（否则 tap 会打空）。
  Future<void> scrollTo(WidgetTester tester, Finder target) async {
    for (var i = 0; i < 8 && !tester.any(target); i++) {
      await tester.drag(find.byType(ListView).first, const Offset(0, -420));
      await tester.pump(const Duration(milliseconds: 120));
    }
    await tester.pumpAndSettle();
    if (tester.any(target)) {
      await tester.ensureVisible(target.first);
      await tester.pumpAndSettle();
    }
  }

  /// 发现页网络请求被 450ms 节流 / 风控退避的定时器卡着，
  /// `pumpAndSettle` 会在「无帧可画」时提前退出 —— 这里手动推进假时钟。
  Future<void> pumpThroughLoad(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 600));
    }
    await tester.pumpAndSettle();
  }

  testWidgets('M1 准出冒烟：三 Tab 壳 + 主题切换 + 二级页返回', (tester) async {
    SharedPreferences.setMockInitialValues({});
    DevFlags.showPanels = true; // App 内默认隐藏开发调试面板，测试里打开保冒烟链路

    final services = await AppServices.bootstrap(isWeb: false);
    addTearDown(services.player.dispose); // M2：测试结束释放 watchdog Timer/观察者
    await tester.pumpWidget(KeleApp(services: services));
    await tester.pumpAndSettle();
    await pumpThroughLoad(tester);

    // ── Tab 1 首页（方案 2 收听台）：空态 + 无播放条 ─────────────────
    expect(find.text('收藏、订阅与本地书，打开就能听'), findsOneWidget);
    expect(find.text('还没有收藏或订阅内容'), findsOneWidget);
    expect(find.byType(MiniPlayer), findsNothing); // 无播放内容 → 不显示播放条

    // ── Tab 2 发现：标题行形态分段控件 + 搜索入口 + 播客频道页签 ────
    await tester.tap(find.text('发现'));
    await tester.pumpAndSettle();
    await pumpThroughLoad(tester);

    // 默认形态为播客：搜索占位、一级分段（播客 / 听书）与内置频道页签
    expect(find.text('搜索播客节目、主播…'), findsOneWidget);
    for (final label in ['播客', '听书']) {
      expect(find.text(label), findsOneWidget);
    }
    for (final label in [
      '热门',
      '商业财经',
      '故事人文',
      '犯罪纪实',
      '喜剧',
      '科技',
      '健康与健身',
      '新闻',
      '英语学习',
    ]) {
      expect(find.text(label), findsOneWidget);
    }

    // flutter_test 环境 HTTP 被挡 → 默认「热门」频道显示错误态 + 重试（不白屏）
    expect(find.text('加载失败'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);

    // 分段控件切到听书：搜索占位与分类页签切到内容配置
    await tester.tap(find.text('听书'));
    await tester.pump();
    await pumpThroughLoad(tester);
    expect(find.text('搜索有声书、相声、播单…'), findsOneWidget);

    // M3：分类页签来自内容配置（assets/api/content_config.json）
    for (final label in ['推荐', '有声书', '相声曲艺', '讲书', '音乐', '电台', '英语听力']) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.text('加载失败'), findsOneWidget); // 当前可见的「推荐」feed
    // 访问过的听书「推荐」与隐藏的播客「热门」都保活 → 2 个错误态
    expect(find.text('加载失败', skipOffstage: false).evaluate().length, 2);

    // 分类切换：另一个 feed 独立加载（IndexedStack 保留访问过的分类）
    await tester.tap(find.text('相声曲艺'));
    await pumpThroughLoad(tester);
    expect(find.text('加载失败'), findsOneWidget); // 当前可见的分类
    // 加上保活的「推荐」与播客「热门」→ 一共 3 个错误态。
    expect(find.text('加载失败', skipOffstage: false).evaluate().length, 3);

    // ── Tab 3 我的：主题切换立即生效 ─────────────────────────────────
    await tester.tap(find.text('我的'));
    await tester.pumpAndSettle();
    await scrollTo(tester, find.text('工程自检 · M1 骨架'));
    expect(find.text('工程自检 · M1 骨架'), findsOneWidget);
    // 默认主题为深空紫夜（#1A1B24 深色视觉）
    expect(services.theme.preset, AppThemePreset.inkNight);

    await tester.tap(find.text('暖纸书卷'));
    await tester.pumpAndSettle();
    expect(services.theme.preset, AppThemePreset.warmPaper);

    await tester.tap(find.text('深空紫夜'));
    await tester.pumpAndSettle();
    expect(services.theme.preset, AppThemePreset.inkNight);

    // ── 二级页：可达 + 返回 + 播放条显隐稳定 ────────────────────────
    // 关于/版本已并入设置页：我的页不再有独立入口
    expect(find.text('关于 / 版本'), findsNothing);
    await scrollTo(tester, find.text('设置'));
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    await scrollTo(tester, find.text('版本与更新'));
    expect(find.text('版本与更新'), findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('工程自检 · M1 骨架'), findsOneWidget);
    expect(find.byType(MiniPlayer), findsNothing); // 无播放内容 → 仍不显示
  });
}
