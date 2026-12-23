import 'package:args/command_runner.dart';
import 'package:collection/collection.dart';
import 'package:file/file.dart';
import 'package:file/local.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:path/path.dart' as p;
import 'package:vgv_ai_cli/src/commands/doctor/model/model.dart';
import 'package:vgv_ai_cli/src/commands/harness_selection.dart';
import 'package:vgv_ai_cli/src/commands/project_selection.dart';
import 'package:vgv_ai_cli/src/commands/user_home.dart';
import 'package:vgv_ai_cli/src/detect/detect.dart';
import 'package:vgv_ai_cli/src/document/document.dart';
import 'package:vgv_ai_cli/src/manifest/manifest.dart';
import 'package:vgv_ai_cli/src/model/model.dart';
import 'package:vgv_ai_cli/src/reconcile/reconcile.dart';
import 'package:vgv_ai_cli/src/resolve/resolve.dart';
import 'package:vgv_ai_cli/src/translate/translate.dart';
import 'package:vgv_ai_plugins/vgv_ai_plugins.dart';

/// {@template doctor_command}
/// Reports, per harness, what VGV installed that is missing, was changed
/// since, or is not what this version would install, and the `install`
/// command that fixes it.
///
/// Whether a file is current comes from a dry run of `install` against the
/// resolved plugins. When they cannot be resolved, that check is skipped and
/// the rest of the report still runs. Resolving them may clone the plugins
/// into `~/.vgv_ai/plugins`, the cache `install` reads them from too. The
/// report ends with one `install` command that fixes everything `install`
/// can.
///
/// It also suggests configuring a harness that is installed but that VGV
/// has not configured, and warns about one VGV configured that is no longer
/// installed. `--only` and `--no-<harness>` narrow the report as they
/// narrow `install`. Never writes harness config or the manifest.
///
/// `--project [<dir>]` checks the project at `dir`, or the working
/// directory, against its `.vgv_ai/manifest.json` instead: every file
/// `install --project` wrote, and the tag and content hash each plugin was
/// installed from. Whoever clones a project may use any harness, so this
/// machine's harnesses are not probed, and a project with nothing installed
/// fails, so CI can gate on it.
/// {@endtemplate}
class DoctorCommand({
  required final Logger _logger,
  final Directory? _home,
  final Map<String, String>? _environment,
  final HarnessDetector _detector = const HarnessDetector(),
  final ManifestAuditor _auditor = const ManifestAuditor(),
  final PluginResolver _resolver = const PluginResolver(),
  final Translator _translator = const Translator(),
  final Reconciler _reconciler = const Reconciler(),
  Directory? workingDirectory,
}) extends Command<int> with HarnessSelection, ProjectSelection {
  /// {@macro doctor_command}
  this {
    addHarnessOptions('Check the Very Good AI tooling for');
    addProjectOption(
      'Check the project at the directory given after the options, or the '
      'working directory, against its .vgv_ai/manifest.json.',
    );
  }

  /// The name the CLI registers `doctor` under, so other code can name it
  /// without constructing one.
  static const String commandName = 'doctor';

  /// The directory a relative `--project` directory is resolved against.
  final Directory _workingDirectory =
      workingDirectory ?? const LocalFileSystem().currentDirectory;

  /// The harnesses that load the shared skills in [scope], so whose
  /// `install` fixes them.
  static Set<Harness> _readShared(Scope scope) => {
    for (final translator in harnessTranslators)
      if (translator.readsSharedSkills(scope)) translator.harness,
  };

  @override
  String get description =>
      'Check that the Very Good AI tooling is installed and current.';

  @override
  String get name => commandName;

  @override
  Future<int> run() async {
    final home = commandHome(_home, _environment);
    if (home == null) {
      _logger.err(
        'Could not find your home directory. Set HOME and run doctor again.',
      );
      return ExitCode.config.code;
    }
    final scope = selectScope(
      home,
      workingDirectory: _workingDirectory,
      action: 'check',
    );

    final store = ManifestStore(scope.root);
    final manifest = _load(store);
    if (manifest == null) return ExitCode.software.code;
    if (scope is ProjectScope && manifest.entries.isEmpty) {
      _logger.err(_nothingInstalled(scope));
      return ExitCode.software.code;
    }

    final selected = onlyHarnesses ?? Harness.values.where(isEnabled).toSet();
    final detected = scope is ProjectScope ? null : await _detect(selected);
    final configured = {for (final entry in manifest.entries) ?entry.owner};
    final installed = configured.intersection(selected);
    final reports = _verify(
      manifest,
      scope,
      installed: installed,
      detected: detected,
      plan: installed.isEmpty
          ? ContentPlan.none()
          : await _plan(manifest, home, scope, installed),
    )..forEach(_report);

    if (reports.isEmpty) _logger.info(_nothingToCheck(manifest, scope));

    // A section install can fix but that no one command covers would make
    // the closing line promise more than it does, so there is none.
    final fix = reports.any((report) => report.needsItsOwnFix)
        ? null
        : FixCommand.combine(reports.map((report) => report.fix));
    if (fix != null) {
      _logger
        ..info('')
        ..info('Run ${lightCyan.wrap('$fix')} to fix everything install can.');
      if (fix.force) {
        _logger.info(
          '${lightCyan.wrap('--force')} applies to every harness listed, '
          "replacing your values wherever they conflict with VGV's.",
        );
      }
    }
    return reports.any((report) => report.hasProblems)
        ? ExitCode.software.code
        : ExitCode.success.code;
  }

  /// The manifest in [store], or null, having said what to do, when it
  /// cannot be read or was written by a newer version.
  InstallManifest? _load(ManifestStore store) {
    final path = store.file.path;
    try {
      final manifest = store.load();
      if (manifest == null) {
        _manual(
          Finding.manual(
            '$path was written by a newer version of vgv_ai.',
            step:
                'Run ${lightCyan.wrap('vgv_ai update')}, then run doctor '
                'again.',
          ),
        );
      }
      return manifest;
    } on FileSystemException catch (error) {
      _manual(
        Finding.manual(
          'Could not read $path: ${error.description}',
          step: 'Check that you can read it, then run doctor again.',
        ),
      );
      return null;
    }
  }

  /// What probing found for each harness of [selected] that is installed on
  /// this machine.
  Future<Map<Harness, HarnessDetection>> _detect(Set<Harness> selected) async {
    final detections = await Future.wait([
      for (final harness in selected)
        _detector.detect(harness).then((found) => MapEntry(harness, found)),
    ]);
    return Map.fromEntries(
      detections.where((detection) => detection.value.installed),
    );
  }

  /// The `install` command that sets [scope] up.
  static String _install(Scope scope) => switch (scope) {
    UserScope() => 'vgv_ai install',
    ProjectScope(:final root) =>
      'vgv_ai install ${ProjectSelection.argument(root.path)}',
  };

  /// Why a project with an empty manifest fails: either nothing was
  /// installed there, or its manifest is gone, and either way nothing
  /// guarantees its setup.
  static String _nothingInstalled(ProjectScope scope) =>
      "VGV AI CLI hasn't installed anything in ${scope.root.path}: "
      '${ManifestStore(scope.root).file.path} records nothing. Run '
      '${lightCyan.wrap(_install(scope))} to set it up.';

  /// Why the report has no sections: nothing is installed yet, or nothing
  /// in scope is configured or detected.
  String _nothingToCheck(InstallManifest manifest, Scope scope) =>
      switch (scope) {
        _ when manifest.entries.isEmpty =>
          "VGV AI CLI hasn't installed anything here yet. Run "
              '${lightCyan.wrap(_install(scope))} to set it up.',
        UserScope() =>
          'Nothing to check: no selected harness is installed on this '
              'machine or configured by VGV AI CLI.',
        ProjectScope() =>
          'Nothing to check: no selected harness is configured by VGV AI '
              'CLI in this project.',
      };

  /// What a dry run of `install` into [scope] for [selected] would do, or
  /// an unchecked plan, having said why, when the plugins cannot be
  /// resolved.
  ///
  /// Harnesses installed from different plugins are planned apart, so a
  /// plugin one of them was installed without is not planned for it.
  Future<ContentPlan> _plan(
    InstallManifest manifest,
    Directory home,
    Scope scope,
    Set<Harness> selected,
  ) async {
    final progress = _logger.progress('Resolving plugins');
    final changes = <AppliedChange>[];
    final directories = <PluginDirectory>[];

    for (final MapEntry(key: only, value: harnesses) in _byPlugins(
      manifest,
      selected,
    ).entries) {
      final resolution = await _resolver.resolve(
        home,
        only: only,
        log: _logger.detail,
        pluginRoot: scope.pluginRoot,
      );
      switch (resolution) {
        case ResolvedAssets(:final assets, directories: final resolved):
          final translation = await _translator.translate(
            assets: assets,
            scope: scope,
            selected: harnesses,
            plugins: resolved,
          );
          changes.addAll(
            _reconciler
                .apply(translation.changes, manifest: manifest, dryRun: true)
                .changes,
          );
          directories.addAll(resolved);
        case UnavailableAssets(:final plugin, :final reasons):
          return _unchecked(progress, 'resolve $plugin', reasons);
        case UnparseableAssets(:final plugin, :final error):
          return _unchecked(progress, 'parse $plugin', ['$error']);
      }
    }

    progress.complete('Resolved plugins');
    return ContentPlan(changes, plugins: directories);
  }

  /// [selected] grouped by the plugin names each harness was installed
  /// from, which the map compares as sets rather than by identity.
  Map<Set<String>, Set<Harness>> _byPlugins(
    InstallManifest manifest,
    Set<Harness> selected,
  ) {
    final groups = EqualityMap<Set<String>, Set<Harness>>(_sets);
    for (final harness in selected) {
      groups
          .putIfAbsent(_installedFrom(manifest, harness), () => {})
          .add(harness);
    }
    return groups;
  }

  /// How a set of plugin names is compared, since two of them are the same
  /// selection whatever order they were built in.
  static const Equality<Set<String>> _sets = SetEquality();

  /// The plugins [harness] was installed from, which for one the manifest
  /// records none for is every pinned plugin, as `install` writes without
  /// `--plugin`.
  Set<String> _installedFrom(InstallManifest manifest, Harness harness) {
    final recorded = _names(manifest.pluginsFor(harness));
    return recorded.isEmpty
        ? {for (final plugin in vgvPlugins) plugin.name}
        : recorded;
  }

  /// An unchecked plan, having failed [progress] and listed [reasons] for
  /// why the CLI could not do [problem], such as `resolve <plugin>`.
  ContentPlan _unchecked(
    Progress progress,
    String problem,
    List<String> reasons,
  ) {
    progress.fail('Could not $problem, so content was not checked');
    for (final reason in reasons) {
      _logger.info('  - $reason');
    }
    return ContentPlan.unchecked(
      Finding.manual(
        'content not checked: could not $problem',
        step: 'Fix what Resolving plugins listed, then run doctor again.',
      ),
    );
  }

  /// The sections of the report: why content was not checked if it was not,
  /// the shared skills when an [installed] harness reads them, and each
  /// harness that is [installed] or [detected], with the plugin versions it
  /// was installed from.
  ///
  /// [installed] are the harnesses of the selected scope VGV configured, and
  /// [detected] what probing found for those of it on this machine, or null
  /// when this machine was not probed, as for a project.
  List<ReportSection> _verify(
    InstallManifest manifest,
    Scope scope, {
    required Set<Harness> installed,
    required Map<Harness, HarnessDetection>? detected,
    required ContentPlan plan,
  }) {
    final readsShared = installed.intersection(_readShared(scope));
    final project = switch (scope) {
      ProjectScope(:final root) => root.path,
      UserScope() => null,
    };

    return [
      if (plan.skipped case final skipped?)
        ReportSection(
          title: 'Plugins',
          installs: installed,
          findings: [skipped],
          project: project,
        ),
      if (readsShared.isNotEmpty && manifest.entriesFor(null).isNotEmpty)
        ReportSection(
          title: 'Shared',
          installs: readsShared,
          plugins: _shared(manifest, readsShared),
          findings: _entryFindings(null, manifest, scope, plan),
          project: project,
        ),
      for (final harness in Harness.values)
        if (installed.contains(harness) ||
            (detected?.containsKey(harness) ?? false))
          _harnessSection(
            harness,
            manifest,
            scope,
            plan,
            isInstalled: installed.contains(harness),
            detected: detected,
          ),
    ];
  }

  /// The section for [harness], which VGV configured when [isInstalled],
  /// with what [detected] found for it on this machine.
  ReportSection _harnessSection(
    Harness harness,
    InstallManifest manifest,
    Scope scope,
    ContentPlan plan, {
    required bool isInstalled,
    required Map<Harness, HarnessDetection>? detected,
  }) {
    final recorded = manifest.pluginsFor(harness);
    return ReportSection(
      title: harness.displayName,
      installs: {harness},
      plugins: _selected(recorded),
      project: switch (scope) {
        ProjectScope(:final root) => root.path,
        UserScope() => null,
      },
      findings: [
        ..._machineFindings(harness, detected, isInstalled: isInstalled),
        if (isInstalled)
          for (final plugin in vgvPlugins)
            ..._pluginFindings(
              plugin,
              recorded.firstWhereOrNull(
                (installed) => installed.name == plugin.name,
              ),
              scope,
              plan,
            ),
        ..._entryFindings(harness, manifest, scope, plan),
      ],
    );
  }

  /// What probing this machine found about [harness] in [detected], which
  /// VGV configured when [isInstalled], or nothing when this machine was not
  /// probed.
  List<Finding> _machineFindings(
    Harness harness,
    Map<Harness, HarnessDetection>? detected, {
    required bool isInstalled,
  }) {
    if (detected == null) return const [];
    final detection = detected[harness];
    return [
      if (detection == null)
        const Finding.warning(
          'not installed on this machine, but VGV AI CLI configured it',
        )
      else
        ?_versionFinding(harness, detection),
      if (!isInstalled)
        const Finding.suggestion(
          "installed, but VGV AI CLI hasn't configured it",
        ),
    ];
  }

  /// What the report says about the pinned [plugin], which a harness was
  /// [installed] from: its version, and in a project, when the version is
  /// current, the tag and content hash it was installed from.
  List<Finding> _pluginFindings(
    PluginRef plugin,
    InstalledPlugin? installed,
    Scope scope,
    ContentPlan plan,
  ) {
    final version = PluginVersion.of(plugin, installed: installed?.version);
    return [
      version.finding,
      if (scope is ProjectScope &&
          installed != null &&
          version.status == PluginStatus.current)
        ?PluginCopy.of(
          plugin,
          recorded: installed.snapshot,
          resolved: plan.sha256Of(plugin.name),
        ).finding,
    ];
  }

  /// What is wrong with the version [detection] found of [harness], or null
  /// when nothing is. One older than [Harness.minimumVersion] ignores some
  /// of what `install` writes, which only updating the harness fixes.
  Finding? _versionFinding(Harness harness, HarnessDetection detection) {
    final name = harness.displayName;
    final minimum = harness.minimumVersion;
    return switch (detection.status) {
      HarnessStatus.outdated => Finding.manual(
        'version ${detection.version} is older than $minimum, the oldest '
        'VGV AI CLI supports',
        step: 'Update $name to $minimum or later.',
      ),
      HarnessStatus.unversioned => Finding.warning(
        'version unknown: could not tell whether it is $minimum or later',
      ),
      HarnessStatus.supported || HarnessStatus.missing => null,
    };
  }

  /// The plugins every harness of [readers] was installed from, or null
  /// when they differ, since one `install` cannot then fix the skills they
  /// share without adding a plugin one of them was left without.
  Set<String>? _shared(InstallManifest manifest, Set<Harness> readers) {
    final selections = EqualitySet<Set<String>>(_sets)
      ..addAll([
        for (final harness in readers) _selected(manifest.pluginsFor(harness)),
      ]);
    return selections.length == 1 ? selections.single : null;
  }

  /// The plugin names a fix must name, or none when [recorded] holds every
  /// pinned plugin, which is what `install` without `--plugin` installs
  /// outside a terminal and pre-selects in one.
  Set<String> _selected(Iterable<InstalledPlugin> recorded) {
    final names = _names(recorded);
    return vgvPlugins.every((plugin) => names.contains(plugin.name))
        ? const {}
        : names;
  }

  /// The names of [plugins].
  static Set<String> _names(Iterable<InstalledPlugin> plugins) => {
    for (final plugin in plugins) plugin.name,
  };

  /// What is wrong with the entries [owner] has in [manifest], and the
  /// files [plan] would add for it.
  List<Finding> _entryFindings(
    Harness? owner,
    InstallManifest manifest,
    Scope scope,
    ContentPlan plan,
  ) => [
    for (final entry in manifest.entriesFor(owner))
      ?_entryFinding(entry, scope, plan),
    for (final path in plan.additions(owner, manifest))
      Finding.stale('new ${_display(path, scope)}'),
  ];

  /// What is wrong with [entry], or null when nothing is.
  ///
  /// An entry [plan] no longer installs is only worth a warning, since
  /// `install` would not put it back. One that is intact but that `install`
  /// would rewrite is stale. Otherwise its health says.
  Finding? _entryFinding(ManifestEntry entry, Scope scope, ContentPlan plan) {
    final path = _display(entry.path, scope);
    if (plan.orphans(entry)) {
      return Finding.warning(
        'orphaned $path: no longer installed by this version of VGV AI CLI',
      );
    }

    final health = _auditor.verify(entry, scope.root.fileSystem);
    return health.status == EntryStatus.intact && plan.writes(entry.path)
        ? Finding.stale('outdated $path')
        : _finding(health, path, scope);
  }

  /// What [health] says is wrong with the file at [path] in [scope], or
  /// null when nothing is.
  Finding? _finding(EntryHealth health, String path, Scope scope) =>
      switch (health.status) {
        EntryStatus.intact => null,
        EntryStatus.missing => Finding.missing(
          'missing $path${_keys(health.missing)}',
        ),
        EntryStatus.drifted => Finding.drifted(
          'changed $path${_keys(health.drifted)}',
        ),
        EntryStatus.unparseable => Finding.manual(
          'cannot parse $path',
          step: 'Fix its syntax, then run ${lightCyan.wrap(_install(scope))}.',
        ),
        EntryStatus.unreadable => Finding.manual(
          'cannot read $path: ${health.error}',
          step: 'Check that you can read it, then run doctor again.',
        ),
      };

  /// Prints [report]'s title, each finding with any manual step, and the
  /// one `install` command that fixes the rest.
  void _report(ReportSection report) {
    final mark = switch (report) {
      ReportSection(hasProblems: true) => lightRed.wrap('✗'),
      ReportSection(hasNotices: true) => lightYellow.wrap('!'),
      _ => lightGreen.wrap('✓'),
    };
    _logger.info('$mark ${report.title}');

    for (final Finding(:message, :step) in report.findings) {
      _logger.info('    $message');
      if (step != null) _logger.info('      $step');
    }

    final fix = report.fix;
    if (fix != null) _logger.info('    Run ${lightCyan.wrap('$fix')}');
  }

  /// Prints a [Finding.manual] that is not about any one harness.
  void _manual(Finding finding) {
    _logger
      ..err(finding.message)
      ..info(finding.step);
  }
}

/// [path] as [scope] is reported in: relative to the user's home, written
/// as `~/...`, or relative to the project.
String _display(String path, Scope scope) => switch (scope) {
  UserScope(:final root) => '~/${p.relative(path, from: root.path)}',
  ProjectScope() => scope.reference(path),
};

/// The key paths or section names [keys] lists, after a colon, or nothing
/// when the whole file is meant.
String _keys(List<String> keys) => keys.isEmpty ? '' : ': ${keys.join(', ')}';
