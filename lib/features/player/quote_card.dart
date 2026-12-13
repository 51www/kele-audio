import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../app/theme/app_tokens.dart';
import '../../app/widgets/glass_panel.dart';
import '../../core/services/quotes/quote_source.dart';
import '../../core/services/reader/reader_annotation_store.dart';

/// 播放页引言卡：一句划线 / 一句内置语料，给封面区一个「阅读感」的落点。
///
/// 设计约束（来自用户）：朴素液态玻璃、**不用正圆**——右侧引号是圆角方形徽章；
/// 不做多个通栏按钮，整卡只在「来自我的划线」时可点，点了去「我的划线」。
class QuoteCard extends StatelessWidget {
  const QuoteCard({super.key, this.onTap});

  /// 可选点击回调；为空时整卡为纯展示（内置语料就是这种情况）。
  final VoidCallback? onTap;

  /// 引号徽章边长。
  static const double badgeSize = 40;

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    // watch：在阅读页新增/删除划线后回到播放页，卡片内容跟着变。
    final annotations = context.watch<ReaderAnnotationStore>();
    final quote = QuoteSource(annotations).resolve();

    final content = Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                quote.text,
                style: tokens.bodyStyle.copyWith(
                  fontSize: 15.5,
                  height: 1.5,
                  fontWeight: FontWeight.w500,
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 5),
              Text(
                quote.meta,
                style: tokens.captionStyle.copyWith(
                  fontSize: 11.5,
                  height: 1.3,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.72),
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
        const SizedBox(width: 10),
        // 引号徽章：圆角方形，避免与「纯圆形」的设计禁区冲突
        Container(
          width: badgeSize,
          height: badgeSize,
          decoration: BoxDecoration(
            color: scheme.primary.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(13),
            border: Border.all(
              color: scheme.primary.withValues(alpha: 0.16),
            ),
          ),
          alignment: Alignment.center,
          child: Icon(
            Icons.format_quote_rounded,
            size: 20,
            color: scheme.primary.withValues(alpha: 0.78),
          ),
        ),
      ],
    );

    final tappable = quote.fromUser && onTap != null;
    return GlassPanel(
      radius: 20,
      blur: 18,
      padding: const EdgeInsets.fromLTRB(16, 13, 12, 13),
      child: tappable
          ? Semantics(
              button: true,
              label: '我的划线，查看全部',
              child: InkWell(
                onTap: onTap,
                borderRadius: BorderRadius.circular(12),
                child: content,
              ),
            )
          : content,
    );
  }
}

/// 从播放页跳「我的划线」页（路径挂在「我的」下，名字见 router）。
void openMyHighlights(BuildContext context) =>
    context.pushNamed('profile-annotations');