String formatBytes(int bytes) {
  const units = <String>['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unitIndex = 0;
  while (value >= 1024 && unitIndex < units.length - 1) {
    value /= 1024;
    unitIndex += 1;
  }
  final decimals = unitIndex == 0 ? 0 : 1;
  return '${value.toStringAsFixed(decimals)} ${units[unitIndex]}';
}

String formatPercent(double? value) {
  return value == null ? '未获取' : '${value.toStringAsFixed(1)}%';
}

String formatTemperature(double? value) {
  return value == null ? '未获取' : '${value.toStringAsFixed(1)} °C';
}

String formatDateTime(DateTime? value) {
  if (value == null) {
    return '—';
  }
  final local = value.toLocal();
  String two(int number) => number.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)} '
      '${two(local.hour)}:${two(local.minute)}:${two(local.second)}';
}

String formatClockTime(DateTime? value) {
  if (value == null) {
    return '—';
  }
  final local = value.toLocal();
  String two(int number) => number.toString().padLeft(2, '0');
  return '${two(local.hour)}:${two(local.minute)}:${two(local.second)}';
}

String formatUptime(int seconds) {
  if (seconds < 0) {
    return '未获取';
  }
  final days = seconds ~/ 86400;
  final hours = (seconds % 86400) ~/ 3600;
  final minutes = (seconds % 3600) ~/ 60;
  final remainingSeconds = seconds % 60;
  if (days > 0) {
    return '$days 天 $hours 小时 $minutes 分';
  }
  if (hours > 0) {
    return '$hours 小时 $minutes 分';
  }
  if (minutes > 0) {
    return '$minutes 分 $remainingSeconds 秒';
  }
  return '$remainingSeconds 秒';
}
