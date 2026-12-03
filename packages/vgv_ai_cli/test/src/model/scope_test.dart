import 'package:file/memory.dart';
import 'package:test/test.dart';
import 'package:vgv_ai_cli/src/model/model.dart';
import 'package:vgv_ai_plugins/vgv_ai_plugins.dart';

void main() {
  const plugin = PluginRef(
    name: 'vgv-wingspan',
    repo: 'VeryGoodOpenSource/vgv-wingspan',
    version: '0.0.5',
    gitRef: 'v0.0.5',
  );

  group(UserScope, () {
    final home = MemoryFileSystem.test().directory('/home/dev');
    final scope = UserScope(home);

    test('is rooted at home', () {
      expect(scope.root, home);
    });

    test('maps a harness to its config directory', () {
      expect(scope.harnessRoot(Harness.codex).path, '/home/dev/.codex');
    });

    test('shares only a file at the root of it', () {
      expect(scope.sharedDepth, 1);
    });

    test('keeps the shared skills in ~/.agents/skills', () {
      expect(scope.skillsRoot.path, '/home/dev/.agents/skills');
    });

    test('spells a path as it is', () {
      expect(
        scope.reference('/home/dev/.agents/skills/testing'),
        '/home/dev/.agents/skills/testing',
      );
    });

    test("cleans up to a harness's config directory", () {
      expect(scope.cleanupRoot(Harness.codex).path, '/home/dev/.codex');
    });

    test('cleans up a shared file to the skills root', () {
      expect(scope.cleanupRoot(null).path, '/home/dev/.agents/skills');
    });

    test('leaves a plugin where it was resolved', () {
      expect(scope.pluginRoot(plugin), isNull);
    });
  });

  group(ProjectScope, () {
    final dir = MemoryFileSystem.test().directory('/work/app');
    final scope = ProjectScope(dir);

    test('is rooted at the project', () {
      expect(scope.root, dir);
    });

    test('maps every harness to the project', () {
      expect(scope.harnessRoot(Harness.codex), dir);
    });

    test('shares a file in a top-level folder of it too', () {
      expect(scope.sharedDepth, 2);
    });

    test('keeps the shared skills in <dir>/.agents/skills', () {
      expect(scope.skillsRoot.path, '/work/app/.agents/skills');
    });

    test('spells a path relative to the project', () {
      expect(
        scope.reference('/work/app/.agents/skills/testing'),
        '.agents/skills/testing',
      );
    });

    test('spells a path with / separators', () {
      final windows = MemoryFileSystem.test(style: FileSystemStyle.windows);
      final scope = ProjectScope(windows.directory(r'C:\work\app'));

      expect(
        scope.reference(r'C:\work\app\.agents\skills\testing'),
        '.agents/skills/testing',
      );
    });

    test('cleans up to the project', () {
      expect(scope.cleanupRoot(Harness.codex), dir);
      expect(scope.cleanupRoot(null), dir);
    });

    test('keeps the plugins in <dir>/.vgv_ai/plugins', () {
      expect(scope.pluginsDirectory.path, '/work/app/.vgv_ai/plugins');
    });

    test('keeps a plugin under .vgv_ai/plugins/<name>@<gitRef>', () {
      expect(scope.pluginRoot(plugin), '.vgv_ai/plugins/vgv-wingspan@v0.0.5');
    });

    test('spells a plugin root with / separators', () {
      final windows = MemoryFileSystem.test(style: FileSystemStyle.windows);
      final scope = ProjectScope(windows.directory(r'C:\work\app'));

      expect(scope.pluginRoot(plugin), '.vgv_ai/plugins/vgv-wingspan@v0.0.5');
    });
  });
}
