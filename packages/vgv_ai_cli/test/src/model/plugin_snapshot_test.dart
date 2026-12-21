import 'package:file/memory.dart';
import 'package:test/test.dart';
import 'package:vgv_ai_cli/src/model/model.dart';
import 'package:vgv_ai_plugins/vgv_ai_plugins.dart';

void main() {
  group(PluginSnapshot, () {
    const snapshot = PluginSnapshot(tag: 'v1.0.0', sha256: 'abc');

    test('takes the tag and hash of a resolved plugin', () {
      final directory = PluginDirectory(
        plugin: const PluginRef(
          name: 'vgv-wingspan',
          repo: 'VeryGoodOpenSource/vgv-wingspan',
          version: '1.0.0',
          gitRef: 'v1.0.0',
        ),
        directory: MemoryFileSystem.test().directory('/plugin'),
        sha256: 'abc',
      );

      expect(PluginSnapshot.of(directory), snapshot);
    });

    test('round trips through JSON', () {
      expect(snapshot.toJson(), {'tag': 'v1.0.0', 'sha256': 'abc'});
      expect(PluginSnapshot.fromJson(snapshot.toJson()), snapshot);
    });

    test('is null for JSON that is not one', () {
      expect(PluginSnapshot.fromJson(null), isNull);
      expect(PluginSnapshot.fromJson('v1.0.0'), isNull);
      expect(PluginSnapshot.fromJson({'tag': 'v1.0.0'}), isNull);
      expect(PluginSnapshot.fromJson({'tag': 1, 'sha256': 'abc'}), isNull);
    });

    test('equals a snapshot with the same tag and hash', () {
      expect(snapshot, const PluginSnapshot(tag: 'v1.0.0', sha256: 'abc'));
      expect(
        snapshot,
        isNot(const PluginSnapshot(tag: 'v1.0.0', sha256: 'def')),
      );
    });
  });
}
