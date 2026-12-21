import 'package:file/file.dart';
import 'package:file/memory.dart';
import 'package:test/test.dart';
import 'package:vgv_ai_cli/src/resolve/content_hash.dart';

void main() {
  group('ContentHash', () {
    late FileSystem fs;
    late Directory plugin;

    setUp(() {
      fs = MemoryFileSystem.test();
      plugin = fs.directory('/plugin')..createSync();
    });

    void write(String path, String contents) =>
        fs.file(fs.path.join(plugin.path, path))
          ..createSync(recursive: true)
          ..writeAsStringSync(contents);

    /// The hash of [plugin] after [change] is made to it.
    String hashAfter(void Function() change) {
      change();
      return plugin.contentHash();
    }

    setUp(() {
      write('.claude-plugin/plugin.json', '{}');
      write('skills/a/SKILL.md', 'a');
    });

    test('is a hex SHA-256', () {
      expect(plugin.contentHash(), matches(RegExp(r'^[0-9a-f]{64}$')));
    });

    test('is the same for the same files, wherever they are', () {
      final copy = fs.directory('/elsewhere/plugin');
      for (final entity in plugin.listSync(recursive: true)) {
        if (entity is! File) continue;
        fs.file(
            fs.path.join(
              copy.path,
              fs.path.relative(entity.path, from: plugin.path),
            ),
          )
          ..createSync(recursive: true)
          ..writeAsBytesSync(entity.readAsBytesSync());
      }

      expect(copy.contentHash(), plugin.contentHash());
    });

    test('changes when a file is edited, added, renamed or removed', () {
      final hashes = [
        plugin.contentHash(),
        hashAfter(() => write('skills/a/SKILL.md', 'b')),
        hashAfter(() => write('skills/b/SKILL.md', 'b')),
        hashAfter(
          () => fs
              .file('/plugin/skills/b/SKILL.md')
              .renameSync('/plugin/skills/b/OTHER.md'),
        ),
        hashAfter(() => fs.file('/plugin/skills/b/OTHER.md').deleteSync()),
      ];

      expect(hashes.toSet(), hasLength(hashes.length - 1));
      expect(hashes.last, hashes[1]);
    });

    test('changes when a file at the top of the plugin is edited', () {
      final hashes = [
        hashAfter(() => write('README.md', 'a')),
        hashAfter(() => write('README.md', 'b')),
      ];

      expect(hashes.toSet(), hasLength(hashes.length));
    });

    test('ignores empty directories and the .git directory', () {
      final before = plugin.contentHash();

      fs.directory('/plugin/empty').createSync();
      write('.git/HEAD', 'ref: refs/heads/main');

      expect(plugin.contentHash(), before);
    });

    test('hashes a symlink by where it points', () {
      write('shared/x.md', 'x');
      final link = fs.link('/plugin/skills/a/x.md')
        ..createSync('../../shared/x.md');
      final before = plugin.contentHash();

      link.updateSync('../../shared/y.md');

      expect(plugin.contentHash(), isNot(before));
    });
  });
}
