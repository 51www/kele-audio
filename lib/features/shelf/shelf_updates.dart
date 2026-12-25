/// 相对时间：刚刚 / N 分钟前 / N 小时前 / 昨天 / N 天前 / MM-DD。
String relativeTimeLabel(DateTime at) {
  final now = DateTime.now();
  final diff = now.difference(at);
  if (diff.inMinutes < 1) return '刚刚';
  if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
  if (diff.inHours < 24) return '${diff.inHours} 小时前';
  final day = DateTime(at.year, at.month, at.day);
  final today = DateTime(now.year, now.month, now.day);
  final days = today.difference(day).inDays;
  if (days <= 1) return '昨天';
  if (days < 7) return '$days 天前';
  final month = at.month.toString().padLeft(2, '0');
  final date = at.day.toString().padLeft(2, '0');
  return '$month-$date';
}
