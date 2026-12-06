// The UI documents a backup carries.
// Split from backup_write_test.dart; assertions and helpers are unchanged.


import 'package:flrone/services/backup_write.dart';
import 'package:flrone/services/boot_guard.dart' show BootGuard;
import 'package:flutter_test/flutter_test.dart';

import 'support/backup_fixture.dart';


void main() {
  group('the UI documents a backup carries', () {
    test('the boot marker is device-local, not backup material', () {
      expect(backupDeviceLocalKeys, contains(BootGuard.preferenceKey));
    });

    test('export drops the boot marker and keeps the user preferences', () {
      final filtered = backupUiDocument(<String, Object?>{
        'preferences': <String, Object?>{
          'theme': 'dark',
          BootGuard.preferenceKey: '{"stage":"starting"}',
        },
      });
      final preferences = filtered['preferences'] as Map;
      expect(preferences['theme'], 'dark');
      expect(preferences.containsKey(BootGuard.preferenceKey), isFalse);
    });

    test(
      'a restore sanitises the container, so a stale marker cannot land',
      () {
        final filtered = backupUiDocument(<String, Object?>{
          'preferences': <String, Object?>{
            BootGuard.preferenceKey: '{"stage":"dead"}',
          },
        });
        expect((filtered['preferences'] as Map).isEmpty, isTrue);
      },
    );

    test("the environment's default payload is already filtered", () {
      final env = envFor('unused/databases/sager_net.db');
      final preferences = env.uiPayload['preferences'] as Map;
      expect(preferences.containsKey(BootGuard.preferenceKey), isFalse);
      expect(preferences['theme'], 'system');
    });

    test('S-02/D-05: the WebDAV account and runtime records never travel', () {
      final filtered = backupUiDocument(<String, Object?>{
        'preferences': <String, Object?>{
          'theme': 'dark',
          'webdavAccount': 'enc:v1:hostile',
          'kernel_applied_options': 'planted-core-config',
          'kernel_applied_fingerprint': 'fp',
        },
      });
      final preferences = filtered['preferences'] as Map;
      expect(preferences.containsKey('webdavAccount'), isFalse);
      expect(preferences.containsKey('kernel_applied_options'), isFalse);
      expect(preferences.containsKey('kernel_applied_fingerprint'), isFalse);
      expect(preferences['theme'], 'dark');
    });
  });
}
