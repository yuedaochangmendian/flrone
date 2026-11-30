import 'package:flrone/box_types.dart' show BoxData;
import 'package:flrone/data/visibility_owners.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('VisibilityOwners.setData', () {
    test('a single owner flips on add and off on remove; repeats do not', () {
      final owners = VisibilityOwners();
      const data = BoxData.logs;
      const owner = Object();

      expect(owners.dataVisible(data), isFalse);
      expect(owners.setData(data, owner, true), isTrue);
      expect(owners.dataVisible(data), isTrue);
      // Re-adding the same owner keeps the set size at one.
      expect(owners.setData(data, owner, true), isFalse);
      expect(owners.dataVisible(data), isTrue);

      expect(owners.setData(data, owner, false), isTrue);
      expect(owners.dataVisible(data), isFalse);
      // Removing an absent owner is a no-op.
      expect(owners.setData(data, owner, false), isFalse);
      expect(owners.dataVisible(data), isFalse);
    });

    test('two owners keep data visible until the last one leaves', () {
      final owners = VisibilityOwners();
      const data = BoxData.memory;
      final first = Object();
      final second = Object();

      expect(owners.setData(data, first, true), isTrue);
      expect(owners.setData(data, second, true), isFalse);
      expect(owners.dataVisible(data), isTrue);
      expect(owners.setData(data, first, false), isFalse);
      expect(owners.dataVisible(data), isTrue);
      expect(owners.setData(data, second, false), isTrue);
      expect(owners.dataVisible(data), isFalse);
    });

    test('a false request still puts the data in dataKeys', () {
      final owners = VisibilityOwners();
      const data = BoxData.logcat;

      expect(owners.dataKeys, isEmpty);
      expect(owners.setData(data, const Object(), false), isFalse);
      expect(owners.dataKeys, contains(data));
      expect(owners.dataVisible(data), isFalse);
    });

    test('data owners are tracked independently per data kind', () {
      final owners = VisibilityOwners();
      final owner = Object();

      expect(owners.setData(BoxData.logs, owner, true), isTrue);
      expect(owners.setData(BoxData.memory, owner, true), isTrue);
      expect(owners.setData(BoxData.logs, owner, false), isTrue);
      expect(owners.dataVisible(BoxData.logs), isFalse);
      expect(owners.dataVisible(BoxData.memory), isTrue);
    });
  });

  group('VisibilityOwners.setGroup', () {
    test('groupsVisible is false until an owner is added', () {
      final owners = VisibilityOwners();
      expect(owners.groupsVisible, isFalse);
    });

    test('reference counting flips only on the first add and last remove', () {
      final owners = VisibilityOwners();
      final first = Object();
      final second = Object();

      expect(owners.setGroup(first, true), isTrue);
      expect(owners.groupsVisible, isTrue);
      expect(owners.setGroup(first, true), isFalse);
      expect(owners.setGroup(second, true), isFalse);
      expect(owners.groupsVisible, isTrue);

      expect(owners.setGroup(first, false), isFalse);
      expect(owners.groupsVisible, isTrue);
      expect(owners.setGroup(second, false), isTrue);
      expect(owners.groupsVisible, isFalse);
      expect(owners.setGroup(second, false), isFalse);
      expect(owners.groupsVisible, isFalse);
    });
  });
}
