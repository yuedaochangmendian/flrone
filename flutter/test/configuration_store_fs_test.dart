// Invalidate races, combined edits and the filesystem lock. Split from configuration_store_test.dart; assertions are unchanged.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flrone/data/configuration_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/configuration_store_support.dart';

void main() {
  group('invalidate vs an in-flight read (FD-03)', () {
    test('an invalidate racing the disk read cannot pin old bytes under a new stamp', () async {
      final memory = MemoryConfigurationStoreFs();
      final fs = _GatedMemoryFs(memory);
      final store = ConfigurationStore(path: profilesPath, fs: fs);
      await store.replaceAll(
        ProfilesDocument(groups: [groupRow(1, name: 'old')]),
      );

      // Drop the replaceAll cache so the next read is a cache-miss load.
      store.invalidate();
      // The first cache-miss read starts and suspends inside the fs — the
      // bytes it already captured are the pre-write ones.
      fs.gateRead = Completer<void>();
      final reading = store.document;
      await fs.firstReadStarted.future.timeout(
        const Duration(seconds: 5),
        onTimeout: () => fail('the store never started the first read'),
      );

      // The owner writes new bytes and the event path invalidates while the
      // read is still suspended (the race the `profiles` event hits).
      memory.externalWrite(profilesPath, _documentJson('new'));
      store.invalidate();

      fs.gateRead!.complete();
      await reading;

      // The generation guard retried: the cached document is the NEW bytes
      // (the unfixed store cached the OLD document under the NEW stamp, and
      // every later read served it).
      final doc = await store.document;
      expect(doc.groups.single.name, 'new');
      expect(fs.readsStarted, 2, reason: 'one gated read plus one retry');
    });
  });

  group('applyCombined terminal check (FD-04)', () {
    test(
      'a missing or re-pointed group refuses the edit without persisting',
      () async {
        final fs = MemoryConfigurationStoreFs();
        final store = ConfigurationStore(path: profilesPath, fs: fs);
        await store.replaceAll(
          ProfilesDocument(groups: [groupRow(1, name: 'sub')]),
        );
        fs.writes = 0;

        // The group the caller planned against no longer exists.
        await expectLater(
          store.applyCombined(
            replaceAll: false,
            profiles: [profileRow(1, gid: 1)],
            allocateIds: true,
            expectedGroupUrls: {1: 'https://x'},
          ),
          throwsA(isA<ConfigurationStaleGroupException>()),
        );

        // The group still exists but its URL moved: the old body's rows and
        // metadata must not land on it.
        await expectLater(
          store.applyCombined(
            replaceAll: false,
            profiles: [profileRow(1, gid: 1)],
            allocateIds: true,
            expectedGroupUrls: {1: 'https://changed'},
          ),
          throwsA(
            isA<ConfigurationStaleGroupException>().having(
              (error) => error.gid,
              'gid',
              1,
            ),
          ),
        );

        // Both refusals happened inside the edit lock: nothing was written.
        expect(fs.writes, 0);
        expect((await store.document).groups.single.id, 1);
        expect(await store.profile(1), isNull);
      },
    );

    test(
      'the healthy path applies when the expected URL still matches',
      () async {
        final fs = MemoryConfigurationStoreFs();
        final store = ConfigurationStore(path: profilesPath, fs: fs);
        await store.replaceAll(
          ProfilesDocument(groups: [groupRow(1, name: 'sub')]),
        );
        fs.writes = 0;

        await store.applyCombined(
          replaceAll: false,
          profiles: [profileRow(1, gid: 1)],
          allocateIds: true,
          expectedGroupUrls: {1: ''},
        );

        expect(fs.writes, 1);
        expect((await store.profile(1))!.gid, 1);
      },
    );
  });
  group('IoConfigurationStoreFs lock: a stale reclaim is a take, not a delete', () {
    const fs = IoConfigurationStoreFs();
    late Directory dir;
    late String path;
    late File lock;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('flrone-lock-');
      path = '${dir.path}${Platform.pathSeparator}profiles.json';
      lock = File('$path.lock');
    });

    tearDown(() async {
      IoConfigurationStoreFs.takeForReap = IoConfigurationStoreFs.renameTake;
      try {
        await dir.delete(recursive: true);
      } on FileSystemException {
        // best effort
      }
    });

    /// A lock older than the reaper's 10 s threshold.
    Future<void> staleLock() async {
      await lock.create(exclusive: true);
      await lock.setLastModified(
        DateTime.now().subtract(const Duration(seconds: 30)),
      );
    }

    test(
      'a lock re-created in the take window is put back, not deleted',
      () async {
        await staleLock();
        // ATOM-2: the holder releases the stale lock and a new writer acquires
        // the same path in the window between the stale decision and the take.
        // The take moves whatever is there now — the LIVE lock — so the recheck
        // must put the name back instead of the old code's bare delete.
        IoConfigurationStoreFs.takeForReap = (from, to) async {
          await from.delete();
          await from.create(exclusive: true);
          return IoConfigurationStoreFs.renameTake(from, to);
        };
        var ran = false;
        final pending = fs.withExclusiveLock<void>(path, () async {
          ran = true;
        });
        // Let the first iteration stat, take, recheck and restore.
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(
          await lock.exists(),
          isTrue,
          reason: 'the live lock a writer created in the window must survive',
        );
        expect(ran, isFalse, reason: 'the caller is still waiting for it');

        // The new holder finishes and releases; the caller then acquires.
        await lock.delete();
        await pending;
        expect(ran, isTrue);
        expect(
          await lock.exists(),
          isFalse,
          reason: 'the caller releases its own lock',
        );
      },
    );

    test(
      'a genuinely stale lock is reclaimed and leaves no duplicate',
      () async {
        await staleLock();
        var ran = false;
        await fs.withExclusiveLock<void>(path, () async {
          ran = true;
        });
        expect(ran, isTrue);
        expect(await lock.exists(), isFalse);
        final leftovers = [
          for (final entity in dir.listSync())
            if (entity.path.contains('.stale-')) entity.path,
        ];
        expect(leftovers, isEmpty, reason: 'the taken duplicate is removed');
      },
    );

    test('a fresh lock is left alone until its holder releases it', () async {
      await lock.create(exclusive: true);
      var ran = false;
      final pending = fs.withExclusiveLock<void>(path, () async {
        ran = true;
      });
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(
        await lock.exists(),
        isTrue,
        reason: 'a lock younger than the threshold is never taken',
      );
      await lock.delete();
      await pending;
      expect(ran, isTrue);
    });
  });

  group('a refused persist (ATOM-3)', () {
    test(
      'a failed write leaves no phantom row in the cached document',
      () async {
        final fs = _FailingWriteFs();
        final store = ConfigurationStore(path: profilesPath, fs: fs);
        await store.replaceAll(ProfilesDocument(groups: [groupRow(1)]));

        fs.failWrites = true;
        await expectLater(
          store.createNode(type: 'vmess', name: 'ghost', gid: 1),
          throwsA(isA<FileSystemException>()),
        );
        expect(fs.files[profilesPath], isNot(contains('ghost')));

        // The edit mutated the cached copy before `write` refused it. The
        // store must not answer with a row the file never received: the next
        // read comes from disk (the old bug left the row visible, and the next
        // successful edit then persisted it as if the save had worked).
        expect(await store.list(), isEmpty);
        expect((await store.document).nextProfileId, 1);
      },
    );
  });
}

/// The serialized document shape [ProfilesDocument.fromJson] accepts, with a
/// single group carrying [name].
String _documentJson(String name) => jsonEncode(<String, dynamic>{
  'version': 1,
  'name': 'profiles',
  'nextProfileId': 1,
  'nextGroupId': 2,
  'profiles': <dynamic>[],
  'groups': <dynamic>[
    <String, dynamic>{'id': 1, 'name': name},
  ],
});

/// A memory fs whose `read` can be suspended AFTER the bytes are captured, so
/// a test can land an external write + invalidate inside the store's load.
class _GatedMemoryFs implements ConfigurationStoreFs {
  _GatedMemoryFs(this._inner);

  final MemoryConfigurationStoreFs _inner;
  Completer<void>? gateRead;
  int readsStarted = 0;

  /// Completes when [read] is first entered, so a test can await the start
  /// instead of polling `readsStarted` against a wall clock.
  final Completer<void> firstReadStarted = Completer<void>();

  @override
  Future<bool> exists(String path) => _inner.exists(path);

  @override
  Future<String> read(String path) async {
    readsStarted++;
    if (!firstReadStarted.isCompleted) firstReadStarted.complete();
    final bytes = await _inner.read(path);
    final gate = gateRead;
    if (gate != null) await gate.future;
    return bytes;
  }

  @override
  Future<void> write(String path, String content) =>
      _inner.write(path, content);

  @override
  Future<void> delete(String path) => _inner.delete(path);

  @override
  Future<int?> size(String path) => _inner.size(path);

  @override
  Future<DateTime?> modified(String path) => _inner.modified(path);

  @override
  Future<T> withExclusiveLock<T>(String path, Future<T> Function() action) =>
      action();
}

/// A memory fs whose writes can be refused, so a test can observe what the
/// store keeps after a persist failed following the in-memory edit.
class _FailingWriteFs extends MemoryConfigurationStoreFs {
  bool failWrites = false;

  @override
  Future<void> write(String path, String content) async {
    if (failWrites) throw const FileSystemException('disk full');
    await super.write(path, content);
  }
}
