/// One formatter for byte counts, shared by the memory panel and the traffic cards.
///
/// Both call sites used to carry near-identical exponent ladders that had already drifted
/// (a space before the unit, a trimmed `.0`, a PB step); this keeps one ladder and the two
/// displays as parameter choices.
String bytesText(
  num value, {
  required List<String> units,
  bool space = true,
  bool trimZero = false,
  int decimals = 1,
}) {
  var size = value.toDouble();
  var unit = 0;
  while (size.abs() >= 1024 && unit < units.length - 1) {
    size /= 1024;
    unit++;
  }
  var text = size.toStringAsFixed(unit == 0 ? 0 : decimals);
  if (trimZero && text.contains('.')) {
    text = text.replaceAll(RegExp(r'0+$'), '');
    if (text.endsWith('.')) text = text.substring(0, text.length - 1);
  }
  return '$text${space ? ' ' : ''}${units[unit]}';
}

/// Memory-sized counts (`0 B`, `1.0 KB`, `175.5 GB`): one decimal past the byte step with
/// the trailing `.0` kept, so aligned rows stay aligned.
String memoryBytesText(num value) =>
    bytesText(value, units: const ['B', 'KB', 'MB', 'GB', 'TB']);

/// Traffic counts (`175.5GB`, `200GB`): one decimal without trailing zeros and no space
/// before the unit, as FlClash renders the subscription quota.
String trafficBytesText(int value) => bytesText(
  value,
  units: const ['B', 'KB', 'MB', 'GB', 'TB', 'PB'],
  space: false,
  trimZero: true,
);
