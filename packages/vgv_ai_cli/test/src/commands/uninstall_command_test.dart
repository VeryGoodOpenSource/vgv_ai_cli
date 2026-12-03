import 'dart:convert';
import 'dart:io' show ProcessResult;

import 'package:file/file.dart';
import 'package:file/memory.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';
import 'package:vgv_ai_cli/src/commands/commands.dart';
import 'package:vgv_ai_cli/src/manifest/manifest.dart';
import 'package:vgv_ai_cli/src/model/model.dart';
import 'package:vgv_ai_cli/src/reconcile/reconcile.dart';
import 'package:vgv_ai_cli/src/resolve/resolve.dart';
import 'package:vgv_ai_plugins/vgv_ai_plugins.dart';

import '../../helpers/clone_plugins.dart';
import '../../helpers/failing_auditor.dart';
import '../../helpers/test_runner.dart';

class const _FakeParser(final PluginAssets assets) implements PluginParser {
  @override
  PluginAssets parse(Directory root, {String? rootReference}) => assets;
}

void main() {
  group(UninstallCommand, () {
    late TestRunner runner;
    late Logger logger;
    late FileSystem fs;
    late Directory home;
    late ManifestStore store;

    /// A directory that cannot be deleted, or null when every one can.
    String? undeletable;

    setUp(() {
      runner = TestRunner();
      logger = runner.logger;
      undeletable = null;
      fs = MemoryFileSystem.test(
        opHandle: (path, operation) {
          if (path == undeletable && operation == FileSystemOp.delete) {
            throw FileSystemException('Cannot delete', path);
          }
        },
      );
      home = fs.directory('/home/dev')..createSync(recursive: true);
      store = ManifestStore(home);
    });

    Future<int> runThroughRunner(UninstallCommand command, List<String> args) =>
        runner.run(['uninstall', ...args], uninstallCommand: command);

    Future<int> runUninstall([
      List<String> args = const [],
      ManifestAuditor auditor = const ManifestAuditor(),
    ]) => runThroughRunner(
      UninstallCommand(logger: logger, home: home, auditor: auditor),
      args,
    );

    File homeFile(String relativePath) =>
        fs.file(fs.path.join(home.path, relativePath));

    File seed(String relativePath, String contents) => homeFile(relativePath)
      ..createSync(recursive: true)
      ..writeAsStringSync(contents);

    /// Installs [changes] with the real reconciler, recording the manifest.
    void install(List<PlannedChange> changes) => store.save(
      const Reconciler().apply(changes, manifest: store.load()!).manifest,
    );

    PlannedChange owned(Harness? harness, String relativePath) =>
        PlannedChange.text(
          file: homeFile(relativePath),
          contents: 'vgv',
          harness: harness,
        );

    PlannedChange json(Harness harness, String relativePath, Object value) =>
        PlannedChange.text(
          file: homeFile(relativePath),
          contents: jsonEncode(value),
          harness: harness,
          mode: ChangeMode.mergeJson,
        );

    Map<String, dynamic> readJson(File file) =>
        jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;

    test('describes itself', () {
      final command = UninstallCommand(logger: logger);

      expect(command.name, UninstallCommand.commandName);
      expect(command.description, contains('Remove'));
    });

    group('with no flags', () {
      test('removes everything the manifest records', () async {
        final settings = seed('.claude/settings.json', '{"theme":"dark"}');
        install([
          owned(null, '.agents/skills/a/SKILL.md'),
          owned(Harness.gemini, '.gemini/commands/vgv/a.toml'),
          json(Harness.claude, '.claude/settings.json', {'vgv': true}),
        ]);

        final exitCode = await runUninstall();

        expect(exitCode, ExitCode.success.code);
        expect(homeFile('.agents/skills/a/SKILL.md').existsSync(), isFalse);
        expect(homeFile('.gemini/commands/vgv/a.toml').existsSync(), isFalse);
        expect(readJson(settings), {'theme': 'dark'});
        expect(store.file.existsSync(), isFalse);
        verify(() => logger.detail('Removed ${settings.path}')).called(1);
        verify(
          () => logger.info(
            '\nRestart your coding agents to pick up the changes.',
          ),
        ).called(1);
      });

      test(
        'says there is nothing to remove when nothing is recorded',
        () async {
          final exitCode = await runUninstall();

          expect(exitCode, ExitCode.success.code);
          expect(store.file.existsSync(), isFalse);
          verify(
            () => logger.info(
              "VGV AI CLI hasn't installed anything here, so there is nothing "
              'to remove.',
            ),
          ).called(1);
        },
      );

      test('exits with an I/O error when an entry fails', () async {
        install([owned(Harness.codex, '.codex/AGENTS.md')]);
        final recorded = store.file.readAsStringSync();

        final exitCode = await runUninstall(const [], const FailingAuditor());

        expect(exitCode, ExitCode.ioError.code);
        expect(store.file.readAsStringSync(), recorded);
        verify(
          () => logger.err(
            'Could not update ${homeFile('.codex/AGENTS.md').path}: '
            'Permission denied',
          ),
        ).called(1);
      });
    });

    group('selection', () {
      const sharedSkill = '.agents/skills/a/SKILL.md';
      const codexFile = '.codex/AGENTS.md';
      const piFile = '.pi/agent/AGENTS.md';

      final sharedStillPresent =
          'Kept the skills in /home/dev/.agents/skills, since your other '
          'coding agents still read them. Run '
          '${lightCyan.wrap('vgv_ai uninstall')} with no harness flags to '
          'remove them.';

      setUp(
        () => install([
          owned(null, sharedSkill),
          owned(Harness.codex, codexFile),
          owned(Harness.pi, piFile),
        ]),
      );

      Set<Harness?> recordedOwners() => {
        for (final entry in store.load()!.entries) entry.owner,
      };

      test('--only removes just the named harnesses', () async {
        final exitCode = await runUninstall(['--only', 'codex']);

        expect(exitCode, ExitCode.success.code);
        expect(homeFile(codexFile).existsSync(), isFalse);
        expect(homeFile(piFile).existsSync(), isTrue);
        expect(homeFile(sharedSkill).existsSync(), isTrue);
        expect(recordedOwners(), {null, Harness.pi});
        verify(() => logger.info(sharedStillPresent)).called(1);
      });

      test('--no-<harness> removes every other harness', () async {
        final exitCode = await runUninstall(['--no-codex']);

        expect(exitCode, ExitCode.success.code);
        expect(homeFile(codexFile).existsSync(), isTrue);
        expect(homeFile(piFile).existsSync(), isFalse);
        expect(homeFile(sharedSkill).existsSync(), isTrue);
        expect(recordedOwners(), {null, Harness.codex});
        verify(() => logger.info(sharedStillPresent)).called(1);
      });

      test('removes the shared skills with every recorded harness', () async {
        final exitCode = await runUninstall([
          '--only',
          'codex',
          '--only',
          'pi',
        ]);

        expect(exitCode, ExitCode.success.code);
        expect(homeFile(sharedSkill).existsSync(), isFalse);
        expect(store.file.existsSync(), isFalse);
        verifyNever(() => logger.info(sharedStillPresent));
      });

      test('--only cannot be combined with a harness flag', () async {
        final exitCode = await runUninstall(['--only', 'codex', '--no-pi']);

        expect(exitCode, ExitCode.usage.code);
        expect(homeFile(codexFile).existsSync(), isTrue);
        verify(() => logger.err('--only cannot be combined with --[no-]pi.'))
            .called(1);
      });

      test('says when --only names a harness with nothing recorded', () async {
        final recorded = store.file.readAsStringSync();

        final exitCode = await runUninstall(['--only', 'gemini']);

        expect(exitCode, ExitCode.success.code);
        expect(homeFile(sharedSkill).existsSync(), isTrue);
        expect(store.file.readAsStringSync(), recorded);
        verify(
          () => logger.info(
            'Nothing to remove for Gemini: VGV AI CLI has not configured it.',
          ),
        ).called(1);
        verify(() => logger.info(sharedStillPresent)).called(1);
        verifyNever(
          () => logger.info('Nothing to remove for the selected harnesses.'),
        );
      });

      test('says when no recorded harness is selected', () async {
        final exitCode = await runUninstall(['--no-codex', '--no-pi']);

        expect(exitCode, ExitCode.success.code);
        expect(homeFile(codexFile).existsSync(), isTrue);
        verify(
          () => logger.info('Nothing to remove for the selected harnesses.'),
        ).called(1);
      });

      test('removes the shared skills when only they are recorded', () async {
        store.save(InstallManifest(store.load()!.entriesFor(null)));

        final exitCode = await runUninstall(['--no-codex']);

        expect(exitCode, ExitCode.success.code);
        expect(homeFile(sharedSkill).existsSync(), isFalse);
        expect(store.file.existsSync(), isFalse);
      });

      test('--only help does not mention detection', () {
        final command = UninstallCommand(logger: logger);

        expect(
          command.argParser.options['only']!.help,
          'Remove the Very Good AI tooling from just these harnesses.',
        );
      });

      test('--only lists what each harness name means', () {
        final command = UninstallCommand(logger: logger);

        expect(command.argParser.options['only']!.allowedHelp, {
          for (final harness in Harness.values)
            harness.name: '${harness.displayName}.',
        });
      });
    });

    group('shared skills and empty directories', () {
      const sharedRemoved =
          'The skills in /home/dev/.agents/skills were installed by VGV AI CLI '
          'and are shared by all your coding agents, so they are being '
          'removed.';

      Directory homeDirectory(String relativePath) =>
          fs.directory(fs.path.join(home.path, relativePath));

      test('a full uninstall removes the skill directories', () async {
        install([
          owned(null, '.agents/skills/a/SKILL.md'),
          owned(null, '.agents/skills/a/references/guide.md'),
          owned(null, '.agents/skills/b/scripts/run.sh'),
        ]);

        await runUninstall();

        expect(homeDirectory('.agents/skills').listSync(), isEmpty);
        verify(() => logger.info(sharedRemoved)).called(1);
      });

      test(
        'says nothing of the shared skills when none are recorded',
        () async {
          install([owned(Harness.codex, '.codex/AGENTS.md')]);

          await runUninstall();

          verifyNever(() => logger.info(sharedRemoved));
        },
      );

      test('removes the harness directories it empties, not the config '
          'root', () async {
        seed('.gemini/settings.json', '{}');
        install([
          owned(Harness.gemini, '.gemini/commands/vgv/a.toml'),
          owned(Harness.pi, '.pi/agent/prompts/a.md'),
        ]);

        await runUninstall();

        expect(homeDirectory('.gemini/commands').existsSync(), isFalse);
        expect(homeDirectory('.gemini').existsSync(), isTrue);
        expect(homeDirectory('.pi/agent/prompts').existsSync(), isFalse);
        expect(homeDirectory('.pi/agent').existsSync(), isTrue);
      });

      test('keeps a directory that still holds a file of the user', () async {
        install([owned(null, '.agents/skills/a/SKILL.md')]);
        final notes = seed('.agents/skills/a/notes.md', 'mine');

        await runUninstall();

        expect(notes.existsSync(), isTrue);
      });

      test(
        'keeps the directory of a file that was only partly removed',
        () async {
          install([owned(null, '.agents/skills/a/SKILL.md')]);
          homeFile('.agents/skills/a/SKILL.md').writeAsStringSync('edited');

          await runUninstall();

          expect(homeFile('.agents/skills/a/SKILL.md').existsSync(), isTrue);
        },
      );

      test('warns when an empty directory cannot be deleted', () async {
        install([owned(null, '.agents/skills/a/SKILL.md')]);
        undeletable = homeDirectory('.agents/skills/a').path;

        final exitCode = await runUninstall();

        expect(exitCode, ExitCode.success.code);
        expect(homeFile('.agents/skills/a/SKILL.md').existsSync(), isFalse);
        verify(
          () => logger.warn(
            'Could not delete the empty directories above '
            '${homeFile('.agents/skills/a/SKILL.md').path}: Cannot delete',
          ),
        ).called(1);
      });
    });

    group('--check', () {
      /// Every path under the root, with the contents of each file.
      Map<String, String> snapshot() => {
        for (final entity in fs.directory('/').listSync(recursive: true))
          entity.path: entity is File ? entity.readAsStringSync() : '',
      };

      setUp(
        () => install([
          owned(null, '.agents/skills/a/SKILL.md'),
          owned(Harness.codex, '.codex/agents/a.toml'),
          owned(Harness.pi, '.pi/agent/AGENTS.md'),
        ]),
      );

      test('removes nothing, not even from the manifest', () async {
        final before = snapshot();

        final exitCode = await runUninstall(['--check']);

        expect(exitCode, ExitCode.success.code);
        expect(snapshot(), before);
      });

      test('lists what would be removed and ends with a note', () async {
        await runUninstall(['--check']);

        verifyInOrder([
          () => logger.info(
            'The skills in /home/dev/.agents/skills were installed by VGV AI '
            'CLI and are shared by all your coding agents, so they would be '
            'removed.',
          ),
          () => logger.info(
            'Would remove ${homeFile('.agents/skills/a/SKILL.md').path}',
          ),
          () => logger.info(
            'Would remove ${homeFile('.codex/agents/a.toml').path}',
          ),
          () => logger.info(
            'Would remove ${homeFile('.pi/agent/AGENTS.md').path}',
          ),
          () => logger.info(
            '\n${lightYellow.wrap('--check')} so nothing was removed.',
          ),
        ]);
      });

      test('lists only what a selection would remove', () async {
        await runUninstall(['--check', '--only', 'codex']);

        verify(
          () => logger.info(
            'Would remove ${homeFile('.codex/agents/a.toml').path}',
          ),
        ).called(1);
        verifyNever(
          () => logger.info(any(that: contains('.pi/agent/AGENTS.md'))),
        );
        verifyNever(() => logger.info(any(that: contains('a/SKILL.md'))));
      });
    });

    group('changes of the user', () {
      late File skill;
      late File settings;
      late File instructions;

      final forceHint = 'Pass ${lightCyan.wrap('--force')} to remove them too.';

      setUp(() {
        skill = homeFile('.agents/skills/a/SKILL.md');
        settings = seed('.claude/settings.json', '{"theme":"dark"}');
        instructions = homeFile('.gemini/GEMINI.md');
        install([
          owned(null, '.agents/skills/a/SKILL.md'),
          json(Harness.claude, '.claude/settings.json', {'vgv': true}),
          PlannedChange.markdown(
            file: instructions,
            contents: 'vgv',
            harness: Harness.gemini,
            section: 'vgv',
          ),
        ]);
        skill.writeAsStringSync('edited');
        settings.writeAsStringSync('{"theme":"dark","vgv":false}');
        instructions.writeAsStringSync(
          instructions.readAsStringSync().replaceFirst('vgv\n', 'mine\n'),
        );
      });

      test('are kept and named without --force', () async {
        final edited = instructions.readAsStringSync();

        final exitCode = await runUninstall();

        expect(exitCode, ExitCode.success.code);
        expect(skill.readAsStringSync(), 'edited');
        expect(readJson(settings), {'theme': 'dark', 'vgv': false});
        expect(instructions.readAsStringSync(), edited);
        for (final file in [skill, settings, instructions]) {
          verify(() => logger.warn('Kept your changes in ${file.path}'))
              .called(1);
        }
        verify(() => logger.info(forceHint)).called(1);
        expect(store.load()!.entries, hasLength(3));
      });

      test('are removed with --force', () async {
        final exitCode = await runUninstall(['--force']);

        expect(exitCode, ExitCode.success.code);
        expect(skill.existsSync(), isFalse);
        expect(readJson(settings), {'theme': 'dark'});
        expect(instructions.existsSync(), isFalse);
        expect(store.file.existsSync(), isFalse);
        verifyNever(() => logger.warn(any()));
        verifyNever(() => logger.info(forceHint));
      });

      test('--check --force lists what --force would remove', () async {
        await runUninstall(['--check', '--force']);

        for (final file in [skill, settings, instructions]) {
          verify(() => logger.info('Would remove ${file.path}')).called(1);
          expect(file.existsSync(), isTrue);
        }
      });
    });

    group('outcomes', () {
      test('warns about a file it cannot parse and exits cleanly', () async {
        final settings = seed('.claude/settings.json', '{}');
        install([
          json(Harness.claude, '.claude/settings.json', {'vgv': true}),
        ]);
        settings.writeAsStringSync('{not json');

        final exitCode = await runUninstall();

        expect(exitCode, ExitCode.success.code);
        expect(settings.readAsStringSync(), '{not json');
        expect(store.load()!.entries, hasLength(1));
        verify(
          () => logger.warn(
            'Left ${settings.path} alone because it could not be parsed.',
          ),
        ).called(1);
      });

      test('forgets a file that is already gone', () async {
        install([owned(Harness.codex, '.codex/AGENTS.md')]);
        homeFile('.codex/AGENTS.md').deleteSync();

        final exitCode = await runUninstall();

        expect(exitCode, ExitCode.success.code);
        expect(store.file.existsSync(), isFalse);
        verify(
          () => logger.detail(
            '${homeFile('.codex/AGENTS.md').path} was already gone',
          ),
        ).called(1);
      });
    });

    group('manifest', () {
      test('keeps what is left to remove', () async {
        install([
          owned(Harness.codex, '.codex/AGENTS.md'),
          owned(Harness.pi, '.pi/agent/AGENTS.md'),
        ]);
        homeFile('.pi/agent/AGENTS.md').writeAsStringSync('edited');

        await runUninstall();

        expect(store.load()!.entries.map((entry) => entry.owner), [Harness.pi]);
      });

      test('deletes one that records nothing it can read', () async {
        store.file
          ..createSync(recursive: true)
          ..writeAsStringSync(
            jsonEncode({
              'version': InstallManifest.version,
              'entries': [
                {'path': '.x/a', 'owner': 'unknown', 'mode': 'own'},
              ],
            }),
          );

        final exitCode = await runUninstall();

        expect(exitCode, ExitCode.success.code);
        expect(store.file.existsSync(), isFalse);
        verify(
          () => logger.info(
            "VGV AI CLI hasn't installed anything here, so there is nothing "
            'to remove.',
          ),
        ).called(1);
        verify(
          () => logger.info(
            'Deleted ${store.file.path}, which records nothing this version '
            'of vgv_ai can read, so the files it recorded were left in place.',
          ),
        ).called(1);
      });

      test('--check keeps one that records nothing it can read', () async {
        store.file
          ..createSync(recursive: true)
          ..writeAsStringSync('not json');

        final exitCode = await runUninstall(['--check']);

        expect(exitCode, ExitCode.success.code);
        expect(store.file.readAsStringSync(), 'not json');
      });

      test('exits with an I/O error when one that records nothing it can '
          'read cannot be deleted', () async {
        store.file
          ..createSync(recursive: true)
          ..writeAsStringSync('not json');
        undeletable = store.file.path;

        final exitCode = await runUninstall();

        expect(exitCode, ExitCode.ioError.code);
        verify(
          () => logger.err(
            any(
              that: startsWith(
                'Could not delete ${store.file.path}, which records nothing '
                'this version of vgv_ai can read: ',
              ),
            ),
          ),
        ).called(1);
      });

      test('removes nothing over one from a newer version', () async {
        final newer = jsonEncode({'version': InstallManifest.version + 1});
        store.file
          ..createSync(recursive: true)
          ..writeAsStringSync(newer);

        final exitCode = await runUninstall();

        expect(exitCode, ExitCode.ioError.code);
        expect(store.file.readAsStringSync(), newer);
        verify(
          () => logger.err(
            'Removed nothing, because ${ManifestStore.unreadable}: '
            '${store.file.path}',
          ),
        ).called(1);
        verify(
          () => logger.err(
            'Run ${lightCyan.wrap('vgv_ai update')}, then run uninstall '
            'again.',
          ),
        ).called(1);
      });

      test('removes nothing when it cannot be read', () async {
        store.file
          ..createSync(recursive: true)
          ..writeAsBytesSync([0xff, 0xfe]);

        final exitCode = await runUninstall();

        expect(exitCode, ExitCode.ioError.code);
        verify(
          () => logger.err(
            any(
              that: startsWith(
                'Removed nothing, because ${store.file.path} could not be '
                'read: ',
              ),
            ),
          ),
        ).called(1);
      });

      test('exits with an I/O error when it cannot be saved', () async {
        install([
          owned(Harness.codex, '.codex/AGENTS.md'),
          owned(Harness.pi, '.pi/agent/AGENTS.md'),
        ]);
        homeFile('.pi/agent/AGENTS.md').writeAsStringSync('edited');
        // Replacing the manifest goes through a temporary file, which a
        // directory in its place blocks.
        fs.directory('${store.file.path}.vgv-tmp').createSync();

        final exitCode = await runUninstall();

        expect(exitCode, ExitCode.ioError.code);
        verify(
          () => logger.err(
            any(
              that: startsWith(
                'Could not record what was removed in ${store.file.path}: ',
              ),
            ),
          ),
        ).called(1);
      });
    });

    group('after install', () {
      /// Every file under home but the CLI's own, with its contents.
      Map<String, String> userFiles() => {
        for (final file in home.listSync(recursive: true).whereType<File>())
          if (!fs.path.isWithin(store.file.parent.path, file.path))
            file.path: file.readAsStringSync(),
      };

      /// Installs one skill and one agent for every harness with the real
      /// translator and reconciler.
      Future<void> installEverything() async {
        final skill = fs.directory('/plugin/skills/green-gate');
        fs.file(fs.path.join(skill.path, 'references', 'guide.md'))
          ..createSync(recursive: true)
          ..writeAsStringSync('guide');
        final assets = PluginAssets(
          skills: [
            SkillAsset(
              name: 'green-gate',
              description: 'Enforces the green gate.',
              body: 'body',
              userInvocable: true,
              allowedTools: const [],
              portableFrontmatter: const {'name': 'green-gate'},
              directory: skill,
            ),
          ],
          agents: const [
            AgentAsset(
              name: 'reviewer',
              description: 'Reviews code.',
              body: 'body',
              skills: [],
            ),
          ],
          mcpServers: const [],
        );

        final exitCode = await runner.run(
          [
            'install',
            for (final harness in Harness.values) ...['--only', harness.name],
          ],
          installCommand: InstallCommand(
            logger: logger,
            home: home,
            resolver: PluginResolver(
              runProcess: clonesPlugins(fs),
              parser: _FakeParser(assets),
            ),
            hasTerminal: false,
          ),
        );
        expect(exitCode, ExitCode.success.code);
      }

      test('uninstall leaves only what was there before', () async {
        // JSON has no comments to keep, so VGV writes it back in one format,
        // which the user's files are already in here.
        void seedJson(String relativePath, Map<String, Object?> value) =>
            seed(relativePath, DocumentFormat.json.encode(value));

        seed('.agents/skills/mine/SKILL.md', 'my skill');
        seedJson('.claude/settings.json', {
          'theme': 'dark',
          'enabledPlugins': {'mine@local': true},
        });
        seedJson('.gemini/settings.json', {
          'ui': {'theme': 'GitHub'},
        });
        seedJson('.config/opencode/opencode.json', {'model': 'mine'});
        seed(
          '.codex/config.toml',
          '# My settings\nmodel = "o3"\n\n[profiles.fast]\nmodel = "mini"\n',
        );
        seed('.codex/AGENTS.md', '# Mine\n\nMy own notes.\n');
        final before = userFiles();

        await installEverything();
        expect(userFiles(), isNot(before));
        final exitCode = await runUninstall();

        expect(exitCode, ExitCode.success.code);
        expect(userFiles(), before);
        expect(store.file.existsSync(), isFalse);
        for (final created in [
          '.agents/skills/green-gate',
          '.gemini/agents',
          '.gemini/commands',
          '.codex/agents',
          '.config/opencode/agents',
          '.config/opencode/commands',
          '.pi/agent/prompts',
        ]) {
          expect(
            fs.directory(fs.path.join(home.path, created)).existsSync(),
            isFalse,
            reason: created,
          );
        }
      });
    });

    group('--project', () {
      late Directory project;
      late ManifestStore projectStore;

      setUp(() {
        project = fs.directory('/work/app')..createSync(recursive: true);
        projectStore = ManifestStore(project);
      });

      Future<int> runInProject(
        List<String> args, {
        Directory? workingDirectory,
      }) => runThroughRunner(
        UninstallCommand(
          logger: logger,
          home: home,
          workingDirectory: workingDirectory ?? project,
        ),
        args,
      );

      File projectFile(String relativePath) =>
          fs.file(fs.path.join(project.path, relativePath));

      /// Installs [paths], each owned by its harness, into the project with
      /// the real reconciler.
      void installInProject(Map<String, Harness?> paths) => projectStore.save(
        const Reconciler().apply([
          for (final MapEntry(key: path, value: harness) in paths.entries)
            PlannedChange.text(
              file: projectFile(path),
              contents: 'vgv',
              harness: harness,
            ),
        ], manifest: projectStore.load()!).manifest,
      );

      const sharedSkill = '.agents/skills/a/SKILL.md';
      const pluginFile = '.vgv_ai/plugins/vgv-ffca-plugin@v1/references/x.md';
      const codexFile = '.codex/agents/a.toml';
      const geminiFile = '.gemini/commands/a.toml';

      const shared =
          'skills in /work/app/.agents/skills and the plugin files in '
          '/work/app/.vgv_ai/plugins';

      group('with a project install', () {
        setUp(
          () => installInProject({
            sharedSkill: null,
            pluginFile: null,
            codexFile: Harness.codex,
            geminiFile: Harness.gemini,
          }),
        );

        test('removes everything the project manifest records', () async {
          final exitCode = await runInProject(['--project']);

          expect(exitCode, ExitCode.success.code);
          expect(project.listSync(), isEmpty);
          verify(
            () => logger.info(
              'The $shared were installed by VGV AI CLI and are shared by all '
              'your coding agents, so they are being removed.',
            ),
          ).called(1);
        });

        test('takes the project from the directory given', () async {
          final exitCode = await runInProject([
            '--project',
            'app',
          ], workingDirectory: fs.directory('/work'));

          expect(exitCode, ExitCode.success.code);
          expect(project.listSync(), isEmpty);
        });

        test('leaves the home install alone', () async {
          install([owned(Harness.codex, codexFile)]);
          final recorded = store.file.readAsStringSync();

          await runInProject(['--project']);

          expect(homeFile(codexFile).existsSync(), isTrue);
          expect(store.file.readAsStringSync(), recorded);
        });

        test('keeps the skills and plugin files for the harnesses left '
            'behind', () async {
          final exitCode = await runInProject(['--project', '--only', 'codex']);

          expect(exitCode, ExitCode.success.code);
          expect(projectFile(codexFile).existsSync(), isFalse);
          expect(projectFile(geminiFile).existsSync(), isTrue);
          expect(projectFile(sharedSkill).existsSync(), isTrue);
          expect(projectFile(pluginFile).existsSync(), isTrue);
          verify(
            () => logger.info(
              'Kept the $shared, since your other coding agents still read '
              'them. Run '
              '${lightCyan.wrap("vgv_ai uninstall --project '/work/app'")} '
              'with no harness flags to remove them.',
            ),
          ).called(1);
        });

        test('--check removes nothing', () async {
          final recorded = projectStore.file.readAsStringSync();

          final exitCode = await runInProject(['--project', '--check']);

          expect(exitCode, ExitCode.success.code);
          expect(projectFile(pluginFile).existsSync(), isTrue);
          expect(projectStore.file.readAsStringSync(), recorded);
          verify(
            () => logger.info('Would remove ${projectFile(pluginFile).path}'),
          ).called(1);
        });
      });

      test('quotes the project in the command it suggests', () async {
        project = fs.directory("/work/it's my app")..createSync();
        projectStore = ManifestStore(project);
        installInProject({
          sharedSkill: null,
          codexFile: Harness.codex,
          geminiFile: Harness.gemini,
        });

        await runInProject(['--project', '--only', 'codex']);

        verify(
          () => logger.info(
            any(
              that: contains(
                lightCyan.wrap(
                  r"vgv_ai uninstall --project '/work/it'\''s my app'",
                ),
              ),
            ),
          ),
        ).called(1);
      });

      test('keeps the .vgv_ai directory while it holds something', () async {
        installInProject({codexFile: Harness.codex});
        final notes = projectFile('.vgv_ai/notes.md')
          ..writeAsStringSync('mine');

        await runInProject(['--project']);

        expect(projectStore.file.existsSync(), isFalse);
        expect(notes.existsSync(), isTrue);
      });

      test('warns when the .vgv_ai directory cannot be deleted', () async {
        installInProject({codexFile: Harness.codex});
        undeletable = projectStore.file.parent.path;

        final exitCode = await runInProject(['--project']);

        expect(exitCode, ExitCode.success.code);
        verify(
          () => logger.warn(
            'Could not delete the empty directories above '
            '${projectStore.file.path}: Cannot delete',
          ),
        ).called(1);
      });

      test('restores the project after a real install', () async {
        final ffca = vgvPlugins.firstWhere(
          (plugin) => plugin.name == 'vgv-ffca-plugin',
        );
        Future<ProcessResult> clonePlugin(
          String executable,
          List<String> arguments, {
          bool runInShell = false,
        }) async {
          void write(String path, String contents) =>
              fs.file(fs.path.join(arguments.last, path))
                ..createSync(recursive: true)
                ..writeAsStringSync(contents);
          write('.claude-plugin/plugin.json', '{}');
          write(
            'skills/audit/SKILL.md',
            '---\nname: audit\ndescription: d\n---\n'
                r'Read ${CLAUDE_PLUGIN_ROOT}/references/x.md'
                '\n',
          );
          write('references/x.md', 'x');
          return ProcessResult(0, 0, '', '');
        }

        // Files the team owns, which uninstall must leave as they are.
        void seedProject(String path, String contents) => projectFile(path)
          ..createSync(recursive: true)
          ..writeAsStringSync(contents);
        seedProject('AGENTS.md', '# Team\n\nOur own notes.\n');
        seedProject('.agents/skills/ours/SKILL.md', 'our skill');
        seedProject(
          '.gemini/settings.json',
          DocumentFormat.json.encode({
            'ui': {'theme': 'GitHub'},
          }),
        );
        Map<String, String> projectFiles() => {
          for (final file
              in project.listSync(recursive: true).whereType<File>())
            file.path: file.readAsStringSync(),
        };
        final before = projectFiles();

        final installed = await runner.run(
          ['install', '--project', '--plugin', ffca.name],
          installCommand: InstallCommand(
            logger: logger,
            home: home,
            resolver: PluginResolver(runProcess: clonePlugin),
            hasTerminal: false,
            workingDirectory: project,
          ),
        );
        expect(installed, ExitCode.success.code);
        expect(
          projectFile(
            '.vgv_ai/plugins/${ffca.name}@${ffca.gitRef}/references/x.md',
          ).existsSync(),
          isTrue,
        );

        final exitCode = await runInProject(['--project']);

        expect(exitCode, ExitCode.success.code);
        expect(projectFiles(), before);
        expect(
          fs.directory(fs.path.join(project.path, '.vgv_ai')).existsSync(),
          isFalse,
        );
      });

      group('usage', () {
        test('names the directory in its invocation', () async {
          await runInProject(['--project', 'a', 'b']);

          verify(() => logger.info(any(that: contains('[--project [<dir>]]'))))
              .called(1);
        });

        test('rejects a directory without --project', () async {
          final exitCode = await runInProject(['/work/app']);

          expect(exitCode, ExitCode.usage.code);
          verify(
            () => logger.err(
              'Unexpected argument "/work/app". Pass --project to uninstall '
              'from a directory.',
            ),
          ).called(1);
        });

        test('rejects more than one directory', () async {
          final exitCode = await runInProject(['--project', 'a', 'b']);

          expect(exitCode, ExitCode.usage.code);
          verify(() => logger.err('--project takes one directory, not 2.'))
              .called(1);
        });

        test('rejects a directory that does not exist', () async {
          final exitCode = await runInProject(['--project', 'missing']);

          expect(exitCode, ExitCode.usage.code);
          verify(() => logger.err('/work/app/missing is not a directory.'))
              .called(1);
        });

        test('rejects the home directory', () async {
          install([owned(Harness.codex, codexFile)]);

          final exitCode = await runInProject(['--project', '/home/dev']);

          expect(exitCode, ExitCode.usage.code);
          expect(homeFile(codexFile).existsSync(), isTrue);
          verify(
            () => logger.err(
              '/home/dev is your home directory. Pass --project a repository '
              'instead.',
            ),
          ).called(1);
        });
      });
    });

    group('the home directory', () {
      test('comes from the environment', () async {
        final exitCode = await runThroughRunner(
          UninstallCommand(
            logger: logger,
            environment: const {'HOME': '/vgv-ai-cli-test-missing-home'},
          ),
          const [],
        );

        expect(exitCode, ExitCode.success.code);
      });

      test('is a config error when it cannot be found', () async {
        final exitCode = await runThroughRunner(
          UninstallCommand(logger: logger, environment: const {}),
          const [],
        );

        expect(exitCode, ExitCode.config.code);
        verify(
          () => logger.err(any(that: contains('Could not find your home'))),
        ).called(1);
      });
    });
  });
}
