import 'package:flrone/common/byte_text.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('bytesText walks the unit ladder the way both call sites did', () {
    const memory = ['B', 'KB', 'MB', 'GB', 'TB'];
    const traffic = ['B', 'KB', 'MB', 'GB', 'TB', 'PB'];
    // (value, the memory panel's rendering, the traffic card's rendering)
    final cases = <(num, String, String)>[
      (0, '0 B', '0B'),
      (999, '999 B', '999B'),
      (1024, '1.0 KB', '1KB'),
      (1536, '1.5 KB', '1.5KB'),
      (1024 * 1024 * 1024 * 175.5, '175.5 GB', '175.5GB'),
      (-1536, '-1.5 KB', '-1.5KB'),
      // Past the last unit both ladders stop where their lists end.
      (2 * 1024 * 1024 * 1024 * 1024 * 1024.0, '2048.0 TB', '2PB'),
    ];
    for (final (value, memoryText, trafficText) in cases) {
      expect(bytesText(value, units: memory), memoryText, reason: '$value B');
      expect(
        bytesText(value, units: traffic, space: false, trimZero: true),
        trafficText,
        reason: '$value B',
      );
    }
  });

  test('memoryBytesText is the panel display and keeps the trailing .0', () {
    expect(memoryBytesText(0), '0 B');
    expect(memoryBytesText(999), '999 B');
    expect(memoryBytesText(200), '200 B');
    expect(memoryBytesText(1024), '1.0 KB');
    expect(memoryBytesText(1536), '1.5 KB');
    expect(memoryBytesText(1024 * 1024 * 1024 * 175.5), '175.5 GB');
    expect(memoryBytesText(-1536), '-1.5 KB');
    // The ladder stops at the last unit, however large the count.
    expect(memoryBytesText(2048 * 1024 * 1024 * 1024.0), '2.0 TB');
  });

  test('trafficBytesText is the card display with trimmed zeros', () {
    expect(trafficBytesText(0), '0B');
    expect(trafficBytesText(999), '999B');
    expect(trafficBytesText(200), '200B');
    expect(trafficBytesText(1024), '1KB');
    expect(trafficBytesText(1536), '1.5KB');
    // 175.5 GiB as a whole number of bytes.
    expect(trafficBytesText((1755 * 1024 * 1024 * 1024) ~/ 10), '175.5GB');
    expect(trafficBytesText(-1536), '-1.5KB');
    // The ladder carries a PB step before it stops.
    expect(trafficBytesText(2048 * 1024 * 1024 * 1024 * 1024), '2PB');
  });
}
