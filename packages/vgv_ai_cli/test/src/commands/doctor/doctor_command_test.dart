import 'dart:convert';

import 'package:file/file.dart';
import 'package:file/memory.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';
import 'package:vgv_ai_cli/src/commands/commands.dart';
import 'package:vgv_ai_cli/src/detect/detect.dart';
import 'package:vgv_ai_cli/src/manifest/manifest.dart';
import 'package:vgv_ai_cli/src/model/model.dart';
import 'package:vgv_ai_cli/src/reconcile/reconcile.dart';
import 'package:vgv_ai_cli/src/resolve/resolve.dart';
import 'package:vgv_ai_cli/src/translate/translate.dart';
import 'package:vgv_ai_plugins/vgv_ai_plugins.dart';

import '../../../helpers/installed_plugins.dart';
import '../../../helpers/test_runner.dart';

class _MockDetector extends Mock implements HarnessDetector;

/// A [PluginResolver] that answers with [resolution], and counts its calls.
class _FakeResolver extends Fake implements PluginResolver {
  AssetResolution resolution = const ResolvedAssets(
    assets: PluginAssets(
      skills: [],
      agents: [],
      mcpServers: [],
      plugins: vgvPlugins,
    ),
    directories: [],
  );

  int calls = 0;

  /// The plugins each call asked for, in order.
  final resolved = <Set<String>?>[];

  /// The sink the command passed for `--verbose` output.
  LogDetail? log;

  /// How the command asked for the plugins' files to be spelled.
  String? Function(PluginRef plugin)? pluginRoot;

  @override
  Future<AssetResolution> resolve(
    Directory home, {
    Set<String>? only,
    LogDetail? log,
    String? Function(PluginRef plugin)? pluginRoot,
  }) async {
    calls++;
    resolved.add(only);
    this.log = log;
    this.pluginRoot = pluginRoot;
    return resolution;
  }
}

/// A [Translator] that plans [changes], and records what it was asked for.
class _FakeTranslator extends Fake implements Translator {
  final changes = <PlannedChange>[];

  Set<Harness>? selected;

  Scope? scope;

  List<PluginDirectory>? plugins;

  @override
  Future<TranslationPlan> translate({
    required PluginAssets assets,
    required Scope scope,
    required Set<Harness> selected,
    List<PluginDirectory> plugins = const [],
  }) async {
    this.selected = selected;
    this.scope = scope;
    this.plugins = plugins;
    return TranslationPlan(shared: TranslationResult(changes: changes));
  }
}

/// A [ManifestAuditor] that reports [unreadable] as unreadable, and verifies
/// everything else for real.
class const _LockedAuditor(final String unreadable) extends ManifestAuditor {
  @override
  EntryHealth verify(ManifestEntry entry, FileSystem fileSystem) =>
      entry.path == unreadable
      ? EntryHealth.unreadable(entry, error: 'Permission denied')
      : super.verify(entry, fileSystem);
}

void main() {
  group(DoctorCommand, () {
    setUpAll(() => registerFallbackValue(Harness.claude));

    late TestRunner runner;
    late Logger logger;
    late FileSystem fs;
    late Directory home;
    late ManifestStore store;
    late HarnessDetector detector;
    late Progress progress;
    late _FakeResolver resolver;
    late _FakeTranslator translator;

    /// Detects exactly [installed], or, when null, the harnesses the
    /// manifest configures.
    void detect([Iterable<Harness>? installed]) {
      when(() => detector.detect(any())).thenAnswer((invocation) async {
        final harnesses =
            installed ??
            [for (final entry in store.load()!.entries) ?entry.owner];
        return harnesses.contains(invocation.positionalArguments.single)
            ? const HarnessDetection.detected(version: '1.0.0')
            : const HarnessDetection.missing();
      });
    }

    setUp(() {
      runner = TestRunner();
      logger = runner.logger;
      progress = runner.progress;
      fs = MemoryFileSystem.test();
      home = fs.directory('/home/dev')..createSync(recursive: true);
      store = ManifestStore(home);
      detector = _MockDetector();
      detect();
      resolver = _FakeResolver();
      translator = _FakeTranslator();
    });

    Future<int> runThroughRunner(DoctorCommand command, List<String> args) =>
        runner.run(['doctor', ...args], doctorCommand: command);

    Future<int> runDoctor({
      List<String> args = const [],
      ManifestAuditor? auditor,
    }) => runThroughRunner(
      DoctorCommand(
        logger: logger,
        home: home,
        detector: detector,
        auditor: auditor ?? const ManifestAuditor(),
        resolver: resolver,
        translator: translator,
      ),
      args,
    );

    File homeFile(String relative) =>
        fs.file(fs.path.join(home.path, relative));

    /// Installs [changes] with the real reconciler, recording the pinned
    /// plugin versions for each harness it writes for, as `install` does,
    /// and plans them again, so they are current unless a test changes the
    /// plan.
    void install(List<PlannedChange> changes) {
      final manifest = const Reconciler()
          .apply(changes, manifest: store.load()!)
          .manifest;
      store.save(
        manifest.withPlugins({
          ...manifest.plugins,
          for (final change in changes)
            if (change.harness case final harness?) ...harness.pinned,
        }),
      );
      translator.changes.addAll(changes);
    }

    PlannedChange owned(String relative, {Harness? harness}) =>
        PlannedChange.text(
          file: homeFile(relative),
          contents: 'vgv',
          harness: harness,
        );

    PlannedChange json(String relative, Object contents, Harness harness) =>
        PlannedChange.text(
          file: homeFile(relative),
          contents: jsonEncode(contents),
          harness: harness,
          mode: ChangeMode.mergeJson,
        );

    /// Every file under the in-memory root, by path, to prove nothing is
    /// written.
    Map<String, String> snapshot() => {
      for (final entity in fs.directory('/').listSync(recursive: true))
        if (entity is File) entity.path: entity.readAsStringSync(),
    };

    void verifyInfo(String message) =>
        verify(() => logger.info(message)).called(1);

    test('reports an intact install per owner and exits 0', () async {
      install([
        owned('.agents/skills/a/SKILL.md'),
        owned('.codex/agents/a.toml', harness: Harness.codex),
      ]);

      final exitCode = await runDoctor();

      expect(exitCode, ExitCode.success.code);
      verifyInfo('✓ Shared');
      verifyInfo('✓ Codex');
      for (final plugin in vgvPlugins) {
        verifyInfo('    ${plugin.name} ${plugin.version}');
      }
    });

    test('reports nothing installed when there is no manifest', () async {
      final exitCode = await runDoctor();

      expect(exitCode, ExitCode.success.code);
      expect(store.file.existsSync(), isFalse);
      verifyInfo(
        "VGV AI CLI hasn't installed anything here yet. Run vgv_ai install "
        'to set it up.',
      );
    });

    test('says when nothing selected is installed or configured', () async {
      install([owned('.codex/agents/a.toml', harness: Harness.codex)]);
      detect(const []);

      final exitCode = await runDoctor(args: ['--only', 'pi']);

      expect(exitCode, ExitCode.success.code);
      verifyInfo(
        'Nothing to check: no selected harness is installed on this machine '
        'or configured by VGV AI CLI.',
      );
    });

    test('reports a missing file with its install fix', () async {
      install([owned('.codex/agents/a.toml', harness: Harness.codex)]);
      homeFile('.codex/agents/a.toml').deleteSync();

      final exitCode = await runDoctor();

      expect(exitCode, ExitCode.software.code);
      verifyInfo('✗ Codex');
      verifyInfo('    missing ~/.codex/agents/a.toml');
      verifyInfo('    Run vgv_ai install --only codex');
    });

    test('reports a changed file with its forced install fix', () async {
      install([owned('.codex/agents/a.toml', harness: Harness.codex)]);
      homeFile('.codex/agents/a.toml').writeAsStringSync('mine');

      final exitCode = await runDoctor();

      expect(exitCode, ExitCode.software.code);
      verifyInfo('    changed ~/.codex/agents/a.toml');
      verifyInfo('    Run vgv_ai install --only codex --force');
    });

    test('prints one fix per section, forced when anything changed', () async {
      install([
        owned('.codex/agents/a.toml', harness: Harness.codex),
        owned('.codex/agents/b.toml', harness: Harness.codex),
      ]);
      homeFile('.codex/agents/a.toml').deleteSync();
      homeFile('.codex/agents/b.toml').writeAsStringSync('mine');

      await runDoctor();

      verifyInfo('    missing ~/.codex/agents/a.toml');
      verifyInfo('    changed ~/.codex/agents/b.toml');
      verifyInfo('    Run vgv_ai install --only codex --force');
      verifyNever(() => logger.info('    Run vgv_ai install --only codex'));
    });

    test('names the keys that are missing or changed', () async {
      install([
        json('.gemini/settings.json', {'theme': 'vgv'}, Harness.gemini),
        json('.opencode/opencode.json', {'model': 'vgv'}, Harness.opencode),
      ]);
      homeFile('.gemini/settings.json').writeAsStringSync('{}');
      homeFile('.opencode/opencode.json')
          .writeAsStringSync(jsonEncode({'model': 'mine'}));

      final exitCode = await runDoctor();

      expect(exitCode, ExitCode.software.code);
      verifyInfo('    missing ~/.gemini/settings.json: theme');
      verifyInfo('    changed ~/.opencode/opencode.json: model');
    });

    test('reports a file it cannot parse with a manual step', () async {
      install([
        json('.gemini/settings.json', {'theme': 'vgv'}, Harness.gemini),
      ]);
      homeFile('.gemini/settings.json').writeAsStringSync('{ not json');

      final exitCode = await runDoctor();

      expect(exitCode, ExitCode.software.code);
      verifyInfo('    cannot parse ~/.gemini/settings.json');
      verifyInfo('      Fix its syntax, then run vgv_ai install.');
    });

    test('reports a file it cannot read with a manual step', () async {
      install([owned('.codex/agents/a.toml', harness: Harness.codex)]);

      final exitCode = await runDoctor(
        auditor: _LockedAuditor(homeFile('.codex/agents/a.toml').path),
      );

      expect(exitCode, ExitCode.software.code);
      verifyInfo('    cannot read ~/.codex/agents/a.toml: Permission denied');
      verifyInfo('      Check that you can read it, then run doctor again.');
    });

    test(
      'fixes shared skills through the configured harnesses that read them',
      () async {
        install([
          owned('.agents/skills/a/SKILL.md'),
          owned('.claude/a.md', harness: Harness.claude),
          owned('.codex/agents/a.toml', harness: Harness.codex),
          owned('.gemini/agents/a.md', harness: Harness.gemini),
        ]);
        homeFile('.agents/skills/a/SKILL.md').deleteSync();

        final exitCode = await runDoctor();

        expect(exitCode, ExitCode.software.code);
        verifyInfo('✗ Shared');
        verifyInfo('    missing ~/.agents/skills/a/SKILL.md');
        verifyInfo('    Run vgv_ai install --only gemini --only codex');
        verifyInfo('✓ Claude Code');
      },
    );

    test('writes nothing, whatever it finds', () async {
      install([
        owned('.agents/skills/a/SKILL.md'),
        owned('.codex/agents/a.toml', harness: Harness.codex),
        json('.gemini/settings.json', {'theme': 'vgv'}, Harness.gemini),
      ]);
      homeFile('.agents/skills/a/SKILL.md').deleteSync();
      homeFile('.codex/agents/a.toml').writeAsStringSync('mine');
      homeFile('.gemini/settings.json').writeAsStringSync('{ not json');
      translator.changes
        ..removeWhere((change) => change.harness == null)
        ..add(owned('.agents/skills/b/SKILL.md'))
        ..add(
          PlannedChange.text(
            file: homeFile('.codex/agents/a.toml'),
            contents: 'vgv, newer',
            harness: Harness.codex,
          ),
        );
      final before = snapshot();

      await runDoctor();

      expect(snapshot(), before);
    });

    group('detection', () {
      void installCodex() => install([
        owned('.agents/skills/a/SKILL.md'),
        owned('.codex/agents/a.toml', harness: Harness.codex),
      ]);

      test('suggests configuring a harness VGV has not, and exits 0', () async {
        installCodex();
        detect(const [Harness.codex, Harness.gemini]);

        final exitCode = await runDoctor();

        expect(exitCode, ExitCode.success.code);
        verifyInfo('! Gemini');
        verifyInfo("    installed, but VGV AI CLI hasn't configured it");
        verifyInfo('    Run vgv_ai install --only gemini');
        verifyInfo('✓ Codex');
        verifyNever(() => logger.info(any(that: endsWith('OpenCode'))));
      });

      test(
        'reports an outdated harness as a manual step, and exits 1',
        () async {
          installCodex();
          when(() => detector.detect(any())).thenAnswer(
            (invocation) async =>
                invocation.positionalArguments.single == Harness.codex
                ? const HarnessDetection.outdated(version: '0.0.1')
                : const HarnessDetection.missing(),
          );

          final exitCode = await runDoctor();

          final minimum = Harness.codex.minimumVersion;
          expect(exitCode, ExitCode.software.code);
          verifyInfo('✗ Codex');
          verifyInfo(
            '    version 0.0.1 is older than $minimum, the oldest VGV AI CLI '
            'supports',
          );
          verifyInfo('      Update Codex to $minimum or later.');
        },
      );

      test(
        'warns that the version of a harness is unknown, and exits 0',
        () async {
          installCodex();
          when(() => detector.detect(any())).thenAnswer(
            (invocation) async =>
                invocation.positionalArguments.single == Harness.codex
                ? const HarnessDetection.unversioned()
                : const HarnessDetection.missing(),
          );

          final exitCode = await runDoctor();

          expect(exitCode, ExitCode.success.code);
          verifyInfo('! Codex');
          verifyInfo(
            '    version unknown: could not tell whether it is '
            '${Harness.codex.minimumVersion} or later',
          );
        },
      );

      test(
        'suggests configuring a harness when nothing is installed',
        () async {
          detect(const [Harness.pi]);

          final exitCode = await runDoctor();

          expect(exitCode, ExitCode.success.code);
          verifyInfo('! Pi');
          verifyInfo('    Run vgv_ai install --only pi');
        },
      );

      test('leaves out the shared skills when no configured harness in '
          'scope reads them', () async {
        installCodex();
        detect(const [Harness.codex, Harness.pi]);

        final exitCode = await runDoctor(args: ['--only', 'pi']);

        expect(exitCode, ExitCode.success.code);
        verifyInfo('! Pi');
        verifyNever(() => logger.info('✓ Shared'));
      });

      test(
        'warns about a configured harness that is gone, and exits 0',
        () async {
          installCodex();
          detect(const []);

          final exitCode = await runDoctor();

          expect(exitCode, ExitCode.success.code);
          verifyInfo('! Codex');
          verifyInfo(
            '    not installed on this machine, but VGV AI CLI configured it',
          );
          verifyNever(() => logger.info(any(that: startsWith('    Run '))));
        },
      );

      test('still fails on a problem beside a warning', () async {
        installCodex();
        detect(const []);
        homeFile('.codex/agents/a.toml').deleteSync();

        final exitCode = await runDoctor();

        expect(exitCode, ExitCode.software.code);
        verifyInfo('✗ Codex');
      });

      test('--only limits the report to the named harnesses', () async {
        installCodex();
        install([owned('.claude/a.md', harness: Harness.claude)]);
        detect(Harness.values);

        final exitCode = await runDoctor(args: ['--only', 'claude']);

        expect(exitCode, ExitCode.success.code);
        verifyInfo('✓ Claude Code');
        verifyNever(() => logger.info('✓ Codex'));
        verifyNever(() => logger.info('✓ Shared'));
        verifyNever(() => logger.info('! Gemini'));
        verifyNever(() => detector.detect(Harness.codex));
      });

      test('--no-<harness> drops one', () async {
        installCodex();
        detect(const [Harness.codex, Harness.gemini]);

        final exitCode = await runDoctor(args: ['--no-codex']);

        expect(exitCode, ExitCode.success.code);
        verifyInfo('! Gemini');
        verifyNever(() => logger.info('✓ Codex'));
        verifyNever(() => detector.detect(Harness.codex));
      });

      test('--only cannot be combined with a harness flag', () async {
        final exitCode = await runDoctor(
          args: ['--only', 'codex', '--no-gemini'],
        );

        expect(exitCode, ExitCode.usage.code);
        verify(
          () => logger.err('--only cannot be combined with --[no-]gemini.'),
        ).called(1);
        verifyNever(() => detector.detect(any()));
      });
    });

    group('content', () {
      PlannedChange rewritten(String relative, {Harness? harness}) =>
          PlannedChange.text(
            file: homeFile(relative),
            contents: 'vgv, newer',
            harness: harness,
          );

      void replan(List<PlannedChange> changes) => translator.changes
        ..clear()
        ..addAll(changes);

      test(
        'checks the configured harnesses in scope against a dry run',
        () async {
          install([
            owned('.codex/agents/a.toml', harness: Harness.codex),
            owned('.pi/agent/a.md', harness: Harness.pi),
          ]);

          final exitCode = await runDoctor(args: ['--no-pi']);

          expect(exitCode, ExitCode.success.code);
          expect(translator.selected, {Harness.codex});
          verify(() => logger.progress('Resolving plugins')).called(1);
          verify(() => progress.complete('Resolved plugins')).called(1);
        },
      );

      test('reports a file install would rewrite as outdated', () async {
        install([owned('.codex/agents/a.toml', harness: Harness.codex)]);
        replan([rewritten('.codex/agents/a.toml', harness: Harness.codex)]);

        final exitCode = await runDoctor();

        expect(exitCode, ExitCode.software.code);
        verifyInfo('✗ Codex');
        verifyInfo('    outdated ~/.codex/agents/a.toml');
        verifyInfo('    Run vgv_ai install --only codex');
      });

      test('reports a changed file as changed, not also outdated', () async {
        install([owned('.codex/agents/a.toml', harness: Harness.codex)]);
        homeFile('.codex/agents/a.toml').writeAsStringSync('mine');
        replan([rewritten('.codex/agents/a.toml', harness: Harness.codex)]);

        final exitCode = await runDoctor();

        expect(exitCode, ExitCode.software.code);
        verifyInfo('    changed ~/.codex/agents/a.toml');
        verifyNever(() => logger.info(any(that: contains('outdated'))));
      });

      test('reports a file this version adds as new', () async {
        install([owned('.codex/agents/a.toml', harness: Harness.codex)]);
        translator.changes.add(
          owned('.codex/agents/b.toml', harness: Harness.codex),
        );

        final exitCode = await runDoctor();

        expect(exitCode, ExitCode.software.code);
        verifyInfo('    new ~/.codex/agents/b.toml');
        verifyInfo('    Run vgv_ai install --only codex');
      });

      group('a skill pointing into the plugin root', () {
        /// The shared skills of a plugin parsed at [path], whose one skill
        /// reads a file through `${CLAUDE_PLUGIN_ROOT}`.
        List<PlannedChange> skillsAt(String path) {
          final root = fs.directory(path);
          root.childFile('skills/a/SKILL.md')
            ..createSync(recursive: true)
            ..writeAsStringSync(
              '---\nname: a\ndescription: d\n---\n'
              r'Read ${CLAUDE_PLUGIN_ROOT}/references/x.md'
              '\n',
            );
          return const SkillsTranslator()
              .translate(
                assets: const ClaudePluginParser().parse(root),
                root: UserScope(home).skillsRoot,
                scope: UserScope(home),
              )
              .changes;
        }

        setUp(
          () => install([
            owned('.codex/agents/a.toml', harness: Harness.codex),
            ...skillsAt('/cache/ffca/0.1.2'),
          ]),
        );

        test('is outdated once the plugin root moves', () async {
          replan([
            owned('.codex/agents/a.toml', harness: Harness.codex),
            ...skillsAt('/cache/ffca/0.1.3'),
          ]);

          final exitCode = await runDoctor();

          expect(exitCode, ExitCode.software.code);
          verifyInfo('✗ Shared');
          verifyInfo('    outdated ~/.agents/skills/a/SKILL.md');
          verifyInfo('    Run vgv_ai install --only codex');
        });

        test('is current while the plugin root stays put', () async {
          final exitCode = await runDoctor();

          expect(exitCode, ExitCode.success.code);
          verifyInfo('✓ Shared');
        });
      });

      test(
        'warns about a file this version no longer installs, and exits 0',
        () async {
          install([
            owned('.codex/agents/a.toml', harness: Harness.codex),
            owned('.codex/agents/b.toml', harness: Harness.codex),
          ]);
          homeFile('.codex/agents/b.toml').deleteSync();
          replan([owned('.codex/agents/a.toml', harness: Harness.codex)]);

          final exitCode = await runDoctor();

          expect(exitCode, ExitCode.success.code);
          verifyInfo('! Codex');
          verifyInfo(
            '    orphaned ~/.codex/agents/b.toml: no longer installed by this '
            'version of VGV AI CLI',
          );
          verifyNever(() => logger.info(any(that: startsWith('    Run '))));
        },
      );

      test('hands the resolver a sink for its verbose output', () async {
        install([owned('.codex/agents/a.toml', harness: Harness.codex)]);

        await runDoctor();

        expect(resolver.calls, 1);
        expect(resolver.log, isNotNull);
        resolver.log!('cloning something');
        verify(() => logger.detail('cloning something')).called(1);
      });

      test('is not checked when nothing in scope is configured', () async {
        install([owned('.codex/agents/a.toml', harness: Harness.codex)]);
        detect(const [Harness.pi]);

        await runDoctor(args: ['--only', 'pi']);

        expect(resolver.calls, 0);
        expect(translator.selected, isNull);
      });

      group('when the plugins cannot be resolved', () {
        setUp(() {
          resolver.resolution = UnavailableAssets(vgvPlugins.first, const [
            'no cache',
            'git is not installed',
          ]);
        });

        test('is skipped with the reasons, and exits 70', () async {
          install([owned('.codex/agents/a.toml', harness: Harness.codex)]);
          replan([]);

          final exitCode = await runDoctor();

          expect(exitCode, ExitCode.software.code);
          expect(translator.selected, isNull);
          verify(
            () => progress.fail(
              'Could not resolve ${vgvPlugins.first}, so content was not '
              'checked',
            ),
          ).called(1);
          verify(() => logger.info('  - no cache')).called(1);
          verify(() => logger.info('  - git is not installed')).called(1);
          verifyInfo('✗ Plugins');
          verifyInfo(
            '    content not checked: could not resolve ${vgvPlugins.first}',
          );
          verifyInfo(
            '      Fix what Resolving plugins listed, then run doctor again.',
          );
          verifyInfo('✓ Codex');
        });

        test('still reports what the manifest answers', () async {
          install([
            owned('.codex/agents/a.toml', harness: Harness.codex),
            owned('.codex/agents/b.toml', harness: Harness.codex),
          ]);
          homeFile('.codex/agents/a.toml').deleteSync();
          homeFile('.codex/agents/b.toml').writeAsStringSync('mine');

          final exitCode = await runDoctor();

          expect(exitCode, ExitCode.software.code);
          verifyInfo('    missing ~/.codex/agents/a.toml');
          verifyInfo('    changed ~/.codex/agents/b.toml');
        });
      });

      test('is skipped and exits 70 when a plugin cannot be parsed', () async {
        resolver.resolution = UnparseableAssets(
          vgvPlugins.first,
          const PluginParseException('/plugin/agents/a.md', 'bad name'),
        );
        install([owned('.codex/agents/a.toml', harness: Harness.codex)]);

        final exitCode = await runDoctor();

        expect(exitCode, ExitCode.software.code);
        verifyInfo(
          '    content not checked: could not parse ${vgvPlugins.first}',
        );
        verify(
          () => progress.fail(
            'Could not parse ${vgvPlugins.first}, so content was not checked',
          ),
        ).called(1);
        verify(
          () =>
              logger.info('  - Could not parse /plugin/agents/a.md: bad name'),
        ).called(1);
      });
    });

    group('plugin versions', () {
      final wingspan = vgvPlugins.first;

      final codexWingspan = Harness.codex.installed(wingspan);

      void installWith(Set<InstalledPlugin> plugins) {
        install([owned('.codex/agents/a.toml', harness: Harness.codex)]);
        store.save(store.load()!.withPlugins(plugins));
      }

      test('an older recorded version exits 70 with the install fix', () async {
        installWith(Harness.codex.pinnedWith(codexWingspan.at('0.0.1')));

        final exitCode = await runDoctor();

        expect(exitCode, ExitCode.software.code);
        verifyInfo('✗ Codex');
        verifyInfo(
          '    ${wingspan.name} 0.0.1 installed, ${wingspan.version} pinned',
        );
        verifyInfo('    Run vgv_ai install --only codex');
      });

      test('a newer recorded version is stale, with the same fix', () async {
        installWith(Harness.codex.pinnedWith(codexWingspan.at('99.0.0')));

        final exitCode = await runDoctor();

        expect(exitCode, ExitCode.software.code);
        verifyInfo(
          '    ${wingspan.name} 99.0.0 installed, newer than the pinned '
          '${wingspan.version}',
        );
        verifyInfo('    Run vgv_ai install --only codex');
      });

      test('a pinned plugin that was never installed is only noted', () async {
        installWith({});

        final exitCode = await runDoctor();

        expect(exitCode, ExitCode.success.code);
        verifyInfo('    ${wingspan.name} ${wingspan.version} not installed');
        // Nothing was recorded, so every pinned plugin is still checked.
        expect(resolver.resolved, [
          {for (final plugin in vgvPlugins) plugin.name},
        ]);
      });

      test(
        'only the plugins a harness was installed from are checked',
        () async {
          installWith({codexWingspan});

          await runDoctor();

          expect(resolver.resolved, [
            {wingspan.name},
          ]);
        },
      );

      test(
        'harnesses installed from different plugins are planned apart',
        () async {
          install([
            owned('.codex/agents/a.toml', harness: Harness.codex),
            owned('.gemini/agents/a.md', harness: Harness.gemini),
          ]);
          store.save(
            store.load()!.withPlugins({
              codexWingspan,
              ...Harness.gemini.pinned,
            }),
          );

          await runDoctor();

          expect(
            resolver.resolved,
            unorderedEquals([
              {wingspan.name},
              {for (final plugin in vgvPlugins) plugin.name},
            ]),
          );
        },
      );

      test(
        'the fix names the plugins the harness was installed from',
        () async {
          install([owned('.codex/agents/a.toml', harness: Harness.codex)]);
          store.save(store.load()!.withPlugins({codexWingspan.at('0.0.1')}));

          await runDoctor();

          verifyInfo(
            '    Run vgv_ai install --only codex --plugin ${wingspan.name}',
          );
        },
      );

      test('are reported under each harness they were installed for', () async {
        install([
          owned('.codex/agents/a.toml', harness: Harness.codex),
          owned('.gemini/agents/a.md', harness: Harness.gemini),
        ]);
        store.save(
          store.load()!.withPlugins({
            ...Harness.codex.pinnedWith(codexWingspan.at('0.0.1')),
            ...Harness.gemini.pinned,
          }),
        );

        await runDoctor();

        verifyInfo('✗ Codex');
        verifyInfo(
          '    ${wingspan.name} 0.0.1 installed, ${wingspan.version} pinned',
        );
        verifyInfo('    Run vgv_ai install --only codex');
        verifyInfo('✓ Gemini');
      });

      test('the shared fix names the plugins its readers share', () async {
        install([
          owned('.agents/skills/a/SKILL.md'),
          owned('.codex/agents/a.toml', harness: Harness.codex),
        ]);
        store.save(store.load()!.withPlugins({codexWingspan}));
        homeFile('.agents/skills/a/SKILL.md').deleteSync();

        await runDoctor();

        verifyInfo('    missing ~/.agents/skills/a/SKILL.md');
        verifyInfo(
          '    Run vgv_ai install --only codex --plugin ${wingspan.name}',
        );
      });

      test('the shared fix is left out when its readers differ', () async {
        install([
          owned('.agents/skills/a/SKILL.md'),
          owned('.codex/agents/a.toml', harness: Harness.codex),
          owned('.gemini/agents/a.md', harness: Harness.gemini),
        ]);
        store.save(
          store.load()!.withPlugins({codexWingspan, ...Harness.gemini.pinned}),
        );
        homeFile('.agents/skills/a/SKILL.md').deleteSync();

        await runDoctor();

        verifyInfo('    missing ~/.agents/skills/a/SKILL.md');
        verifyNever(
          () =>
              logger.info('    Run vgv_ai install --only gemini --only codex'),
        );
      });

      test(
        'nothing closes the report when the shared fix is left out',
        () async {
          install([
            owned('.agents/skills/a/SKILL.md'),
            owned('.codex/agents/a.toml', harness: Harness.codex),
            owned('.gemini/agents/a.md', harness: Harness.gemini),
          ]);
          store.save(
            store.load()!.withPlugins({
              codexWingspan,
              ...Harness.gemini.pinned,
            }),
          );
          homeFile('.agents/skills/a/SKILL.md').deleteSync();
          homeFile('.codex/agents/a.toml').deleteSync();

          await runDoctor();

          verifyInfo(
            '    Run vgv_ai install --only codex --plugin ${wingspan.name}',
          );
          verifyNever(
            () => logger.info(
              any(that: endsWith('to fix everything install can.')),
            ),
          );
        },
      );

      test('are not reported for a harness VGV has not configured', () async {
        installWith({});
        detect(const [Harness.codex, Harness.pi]);

        final exitCode = await runDoctor(args: ['--only', 'pi']);

        expect(exitCode, ExitCode.success.code);
        verifyNever(() => logger.info(any(that: contains(wingspan.name))));
      });
    });

    group('the combined fix', () {
      String combined(String command) =>
          'Run $command to fix everything install can.';

      final forceNote =
          '${lightCyan.wrap('--force')} applies to every harness listed, '
          "replacing your values wherever they conflict with VGV's.";

      void verifyNoCombined() => verifyNever(
        () =>
            logger.info(any(that: endsWith('to fix everything install can.'))),
      );

      test('installs every harness with a problem', () async {
        install([
          owned('.codex/agents/a.toml', harness: Harness.codex),
          owned('.gemini/agents/a.md', harness: Harness.gemini),
        ]);
        homeFile('.codex/agents/a.toml').deleteSync();
        translator.changes.add(
          PlannedChange.text(
            file: homeFile('.gemini/agents/a.md'),
            contents: 'vgv, newer',
            harness: Harness.gemini,
          ),
        );

        final exitCode = await runDoctor();

        expect(exitCode, ExitCode.software.code);
        verifyInfo(combined('vgv_ai install --only gemini --only codex'));
        verifyNever(() => logger.info(forceNote));
      });

      test('forces when anything drifted', () async {
        install([
          owned('.codex/agents/a.toml', harness: Harness.codex),
          owned('.gemini/agents/a.md', harness: Harness.gemini),
        ]);
        homeFile('.codex/agents/a.toml').deleteSync();
        homeFile('.gemini/agents/a.md').writeAsStringSync('mine');

        await runDoctor();

        verifyInfo(
          combined('vgv_ai install --only gemini --only codex --force'),
        );
        verifyInfo(forceNote);
      });

      test('maps shared problems to the harnesses that read them', () async {
        install([
          owned('.agents/skills/a/SKILL.md'),
          owned('.claude/a.md', harness: Harness.claude),
          owned('.pi/agent/a.md', harness: Harness.pi),
        ]);
        homeFile('.agents/skills/a/SKILL.md').deleteSync();

        await runDoctor();

        verifyInfo(combined('vgv_ai install --only pi'));
      });

      test('includes a suggested harness', () async {
        install([owned('.codex/agents/a.toml', harness: Harness.codex)]);
        detect(const [Harness.codex, Harness.pi]);

        final exitCode = await runDoctor();

        expect(exitCode, ExitCode.success.code);
        verifyInfo(combined('vgv_ai install --only pi'));
      });

      test('is left out of a healthy install', () async {
        install([owned('.codex/agents/a.toml', harness: Harness.codex)]);

        await runDoctor();

        verifyNoCombined();
      });

      test('leaves out what install cannot fix', () async {
        install([
          json('.gemini/settings.json', {'theme': 'vgv'}, Harness.gemini),
          owned('.codex/agents/a.toml', harness: Harness.codex),
          owned('.pi/agent/a.md', harness: Harness.pi),
        ]);
        homeFile('.gemini/settings.json').writeAsStringSync('{ not json');
        homeFile('.pi/agent/a.md').deleteSync();

        final exitCode = await runDoctor(
          auditor: _LockedAuditor(homeFile('.codex/agents/a.toml').path),
        );

        expect(exitCode, ExitCode.software.code);
        verifyInfo('      Fix its syntax, then run vgv_ai install.');
        verifyInfo('      Check that you can read it, then run doctor again.');
        verifyInfo(combined('vgv_ai install --only pi'));
      });

      test('is left out when only manual steps remain', () async {
        install([
          json('.gemini/settings.json', {'theme': 'vgv'}, Harness.gemini),
        ]);
        homeFile('.gemini/settings.json').writeAsStringSync('{ not json');

        final exitCode = await runDoctor();

        expect(exitCode, ExitCode.software.code);
        verifyNoCombined();
      });
    });

    group('--project', () {
      late Directory project;
      late ManifestStore projectStore;

      setUp(() {
        project = fs.directory('/work/app')..createSync(recursive: true);
        projectStore = ManifestStore(project);
        resolver.resolution = ResolvedAssets(
          assets: const PluginAssets(
            skills: [],
            agents: [],
            mcpServers: [],
            plugins: vgvPlugins,
          ),
          directories: [
            for (final plugin in vgvPlugins)
              PluginDirectory(
                plugin: plugin,
                directory: fs.directory('/cache/${plugin.name}'),
                sha256: 'hash-${plugin.name}',
              ),
          ],
        );
      });

      Future<int> runInProject(
        List<String> args, {
        Directory? workingDirectory,
      }) => runThroughRunner(
        DoctorCommand(
          logger: logger,
          home: home,
          detector: detector,
          resolver: resolver,
          translator: translator,
          workingDirectory: workingDirectory ?? project,
        ),
        args,
      );

      File projectFile(String relative) =>
          fs.file(fs.path.join(project.path, relative));

      PlannedChange projectOwned(String relative, {Harness? harness}) =>
          PlannedChange.text(
            file: projectFile(relative),
            contents: 'vgv',
            harness: harness,
          );

      /// What `install --project` records for [plugin]: its pinned tag and
      /// the hash the resolver answers with.
      PluginSnapshot pinnedSnapshot(PluginRef plugin) =>
          PluginSnapshot(tag: plugin.gitRef, sha256: 'hash-${plugin.name}');

      /// Installs [changes] into the project, recording every pinned plugin
      /// for each harness it writes for, from [snapshot] or the pinned one,
      /// and plans them again, so they are current.
      void installInProject(
        List<PlannedChange> changes, {
        PluginSnapshot? Function(PluginRef plugin)? snapshot,
        String Function(PluginRef plugin)? version,
      }) {
        final manifest = const Reconciler()
            .apply(changes, manifest: projectStore.load()!)
            .manifest;
        projectStore.save(
          manifest.withPlugins({
            for (final change in changes)
              if (change.harness case final harness?)
                for (final plugin in vgvPlugins)
                  InstalledPlugin(
                    harness: harness,
                    name: plugin.name,
                    version: version?.call(plugin) ?? plugin.version,
                    snapshot: snapshot == null
                        ? pinnedSnapshot(plugin)
                        : snapshot(plugin),
                  ),
          }),
        );
        translator.changes.addAll(changes);
      }

      const codexAgent = '.codex/agents/a.toml';
      const sharedSkill = '.agents/skills/a/SKILL.md';

      void installCodex({
        PluginSnapshot? Function(PluginRef plugin)? snapshot,
        String Function(PluginRef plugin)? version,
      }) => installInProject(
        [
          projectOwned(sharedSkill),
          projectOwned(codexAgent, harness: Harness.codex),
        ],
        snapshot: snapshot,
        version: version,
      );

      test('reports an intact project install and exits 0', () async {
        installCodex();

        final exitCode = await runInProject(['--project']);

        expect(exitCode, ExitCode.success.code);
        verifyInfo('✓ Shared');
        verifyInfo('✓ Codex');
        for (final plugin in vgvPlugins) {
          verifyInfo('    ${plugin.name} ${plugin.version}');
        }
        verifyNever(
          () => logger.info(any(that: startsWith('Run vgv_ai install'))),
        );
      });

      test('plans a project install from the project manifest', () async {
        installCodex();

        await runInProject(['--project']);

        expect(translator.scope, isA<ProjectScope>());
        expect(translator.scope?.root.path, project.path);
        expect(translator.selected, {Harness.codex});
        expect(translator.plugins, hasLength(vgvPlugins.length));
        expect(
          resolver.pluginRoot?.call(vgvPlugins.first),
          '.vgv_ai/plugins/${vgvPlugins.first.name}@'
          '${vgvPlugins.first.gitRef}',
        );
      });

      test('does not probe the harnesses on this machine', () async {
        installCodex();

        await runInProject(['--project']);

        verifyNever(() => detector.detect(any()));
        verifyNever(
          () => logger.info(any(that: contains('not installed on this'))),
        );
        verifyNever(
          () => logger.info(any(that: contains("hasn't configured it"))),
        );
      });

      test('a changed file exits 70 with a forced project fix', () async {
        installCodex();
        projectFile(codexAgent).writeAsStringSync('edited');

        final exitCode = await runInProject(['--project']);

        expect(exitCode, ExitCode.software.code);
        verifyInfo('✗ Codex');
        verifyInfo('    changed $codexAgent');
        final fix = lightCyan.wrap(
          "vgv_ai install --only codex --force --project '/work/app'",
        );
        verifyInfo('    Run $fix');
        verifyInfo('Run $fix to fix everything install can.');
      });

      test('a missing file exits 70, named relative to the project', () async {
        installCodex();
        projectFile(sharedSkill).deleteSync();

        final exitCode = await runInProject(['--project']);

        expect(exitCode, ExitCode.software.code);
        verifyInfo('✗ Shared');
        verifyInfo('    missing $sharedSkill');
      });

      test('a plugin installed from another tag exits 70', () async {
        final plugin = vgvPlugins.first;
        installCodex(
          snapshot: (installed) => installed == plugin
              ? PluginSnapshot(tag: 'v0.0.1', sha256: 'hash-${plugin.name}')
              : pinnedSnapshot(installed),
        );

        final exitCode = await runInProject(['--project']);

        expect(exitCode, ExitCode.software.code);
        verifyInfo('✗ Codex');
        verifyInfo(
          '    ${plugin.name} installed from tag v0.0.1, ${plugin.gitRef} '
          'pinned',
        );
      });

      test('a plugin whose content hash changed exits 70', () async {
        final plugin = vgvPlugins.first;
        installCodex(
          snapshot: (installed) => installed == plugin
              ? PluginSnapshot(tag: plugin.gitRef, sha256: 'other')
              : pinnedSnapshot(installed),
        );

        final exitCode = await runInProject(['--project']);

        expect(exitCode, ExitCode.software.code);
        verifyInfo(
          '    ${plugin.name} changed since install: its files no longer '
          'hash to what ${plugin.gitRef} resolves to',
        );
      });

      test('an older plugin version is reported once', () async {
        final plugin = vgvPlugins.first;
        installCodex(
          version: (installed) =>
              installed == plugin ? '0.0.1' : installed.version,
          snapshot: (installed) => installed == plugin
              ? const PluginSnapshot(tag: 'v0.0.1', sha256: 'old')
              : pinnedSnapshot(installed),
        );

        final exitCode = await runInProject(['--project']);

        expect(exitCode, ExitCode.software.code);
        verifyInfo(
          '    ${plugin.name} 0.0.1 installed, ${plugin.version} pinned',
        );
        verifyNever(
          () => logger.info(any(that: contains('installed from tag'))),
        );
      });

      test('a plugin with no snapshot recorded is only noted', () async {
        installCodex(snapshot: (_) => null);

        final exitCode = await runInProject(['--project']);

        expect(exitCode, ExitCode.success.code);
        verifyInfo('! Codex');
        for (final plugin in vgvPlugins) {
          verifyInfo(
            '    ${plugin.name} has no tag or content hash recorded, so its '
            'copy was not checked',
          );
        }
      });

      test('a project with nothing installed exits 70', () async {
        final exitCode = await runInProject(['--project']);

        expect(exitCode, ExitCode.software.code);
        verify(
          () => logger.err(
            "VGV AI CLI hasn't installed anything in ${project.path}: "
            '${projectStore.file.path} records nothing. Run '
            "${lightCyan.wrap("vgv_ai install --project '/work/app'")} to set "
            'it up.',
          ),
        ).called(1);
        expect(resolver.calls, 0);
      });

      test('nothing selected that the project configures exits 0', () async {
        installCodex();

        final exitCode = await runInProject(['--project', '--only', 'gemini']);

        expect(exitCode, ExitCode.success.code);
        verifyInfo(
          'Nothing to check: no selected harness is configured by VGV AI '
          'CLI in this project.',
        );
      });

      test('takes the project from the directory given', () async {
        installCodex();
        projectFile(codexAgent).deleteSync();

        final exitCode = await runInProject([
          '--project',
          'app',
        ], workingDirectory: fs.directory('/work'));

        expect(exitCode, ExitCode.software.code);
        verifyInfo('    missing $codexAgent');
      });

      test('a directory without --project is a usage error', () async {
        final exitCode = await runInProject(['app']);

        expect(exitCode, ExitCode.usage.code);
      });

      test('leaves every file as it is', () async {
        installCodex();
        projectFile(codexAgent).writeAsStringSync('edited');
        final before = snapshot();

        await runInProject(['--project']);

        expect(snapshot(), before);
      });
    });

    group('the manifest', () {
      test('from a newer version exits 70 with a manual step', () async {
        final newer = jsonEncode({'version': InstallManifest.version + 1});
        store.file
          ..createSync(recursive: true)
          ..writeAsStringSync(newer);

        final exitCode = await runDoctor();

        expect(exitCode, ExitCode.software.code);
        expect(store.file.readAsStringSync(), newer);
        verify(
          () => logger.err(
            '${store.file.path} was written by a newer version of vgv_ai.',
          ),
        ).called(1);
        verifyInfo('Run vgv_ai update, then run doctor again.');
        verifyNever(
          () => logger.info(any(that: endsWith('fix everything install can.'))),
        );
      });

      test('that cannot be read exits 70 with a manual step', () async {
        store.file
          ..createSync(recursive: true)
          ..writeAsBytesSync([0xff, 0xfe]);

        final exitCode = await runDoctor();

        expect(exitCode, ExitCode.software.code);
        verify(
          () => logger.err(
            any(that: startsWith('Could not read ${store.file.path}: ')),
          ),
        ).called(1);
        verifyInfo('Check that you can read it, then run doctor again.');
      });
    });

    test('describes itself', () {
      final command = DoctorCommand(logger: logger);

      expect(command.name, 'doctor');
      expect(command.description, isNotEmpty);
    });

    group('the home directory', () {
      test('comes from the environment', () async {
        final exitCode = await runThroughRunner(
          DoctorCommand(
            logger: logger,
            environment: {'HOME': '/nowhere/${DateTime.now().microsecond}'},
            detector: detector,
          ),
          const [],
        );

        expect(exitCode, ExitCode.success.code);
        verifyInfo(
          "VGV AI CLI hasn't installed anything here yet. Run vgv_ai "
          'install to set it up.',
        );
      });

      test('is a config error when it cannot be found', () async {
        final exitCode = await runThroughRunner(
          DoctorCommand(logger: logger, environment: const {}),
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
