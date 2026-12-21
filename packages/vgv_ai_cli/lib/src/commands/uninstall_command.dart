import 'package:args/command_runner.dart';
import 'package:file/file.dart';
import 'package:file/local.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:vgv_ai_cli/src/commands/empty_directories.dart';
import 'package:vgv_ai_cli/src/commands/harness_selection.dart';
import 'package:vgv_ai_cli/src/commands/project_selection.dart';
import 'package:vgv_ai_cli/src/commands/reporting_manifest_store.dart';
import 'package:vgv_ai_cli/src/commands/user_home.dart';
import 'package:vgv_ai_cli/src/document/document.dart';
import 'package:vgv_ai_cli/src/manifest/manifest.dart';
import 'package:vgv_ai_cli/src/model/model.dart';

/// {@template uninstall_command}
/// Takes back what the install manifest proves VGV wrote, and nothing else.
///
/// The harnesses come from the manifest, never from detection, so a harness
/// that was uninstalled since can still be cleaned up.
///
/// * `--check` prints what would be removed without removing anything.
/// * `--force` also removes what VGV wrote that you have changed since.
/// * `--only` removes the tooling from just the named harnesses.
/// * `--no-<harness>` leaves one harness's tooling in place. It cannot be
///   combined with `--only`.
/// * `--project [<dir>]` removes what `install --project` wrote to the project
///   at `dir`, or the working directory, as its `.vgv_ai/manifest.json`
///   records, including the plugin files copied under `.vgv_ai/plugins`.
///   Files the manifest does not record, such as the project's `AGENTS.md`,
///   are left alone, and a config file VGV merged into keeps everything but
///   its values.
///
/// The shared skills, and in a project the plugin files, are removed only
/// when every harness the manifest records is, since the harnesses that are
/// left still read them.
/// {@endtemplate}
class UninstallCommand({
  required final Logger _logger,
  final Directory? _home,
  final Map<String, String>? _environment,
  final ManifestAuditor _auditor = const ManifestAuditor(),
  Directory? workingDirectory,
}) extends Command<int> with HarnessSelection, ProjectSelection {
  /// {@macro uninstall_command}
  this {
    argParser
      ..addFlag(
        'check',
        help: 'Print what would be removed without removing anything.',
        negatable: false,
      )
      ..addFlag(
        'force',
        help: 'Also remove what install wrote that you have changed since.',
        negatable: false,
      );
    addHarnessOptions(
      'Remove the Very Good AI tooling from',
      only: 'just these harnesses.',
    );
    addProjectOption(
      'Remove what install wrote to the project at the directory given '
      'after the options, or the working directory.',
    );
  }

  /// The name the CLI registers `uninstall` under, so other code can name it
  /// without constructing one.
  static const String commandName = 'uninstall';

  /// The directory a relative `--project` directory is resolved against.
  final Directory _workingDirectory =
      workingDirectory ?? const LocalFileSystem().currentDirectory;

  /// The outcomes where something the user changed was kept.
  static const Set<ReverseOutcome> _kept = {
    ReverseOutcome.partial,
    ReverseOutcome.skipped,
  };

  /// The outcomes that take something of VGV's out of a file.
  static const Set<ReverseOutcome> _changed = {
    ReverseOutcome.removed,
    ReverseOutcome.partial,
  };

  @override
  String get description =>
      'Remove the Very Good AI tooling installed for your coding agents.';

  @override
  String get name => commandName;

  @override
  Future<int> run() async {
    final dryRun = argResults!['check'] == true;
    final force = argResults!['force'] == true;
    final only = onlyHarnesses;
    final selected = only ?? Harness.values.where(isEnabled).toSet();

    final home = commandHome(_home, _environment);
    if (home == null) {
      _logger.err(
        'Could not find your home directory. Set HOME and run uninstall '
        'again.',
      );
      return ExitCode.config.code;
    }
    final scope = selectScope(
      home,
      workingDirectory: _workingDirectory,
      action: 'uninstall from',
    );

    final manifestStore = ManifestStore(scope.root);
    final store = ReportingManifestStore(
      manifestStore,
      _logger,
      nothingDone: 'Removed nothing',
      done: 'removed',
      retry: 'uninstall',
    );
    final manifest = store.load();
    if (manifest == null) return ExitCode.ioError.code;
    if (manifest.entries.isEmpty) {
      _logger.info(
        "VGV AI CLI hasn't installed anything here, so there is nothing to "
        'remove.',
      );
      return dryRun
          ? ExitCode.success.code
          : _deleteUnreadable(manifestStore.file);
    }

    final recorded = {for (final entry in manifest.entries) ?entry.owner};
    _reportUnconfigured((only ?? const {}).difference(recorded));

    // The harnesses left behind still read the shared skills, and in a
    // project the plugin files, so they go only with the last of them.
    final full = selected.containsAll(recorded);
    final owners = {...recorded.intersection(selected), if (full) null};
    final hasShared = manifest.entriesFor(null).isNotEmpty;
    if (full && hasShared) _reportSharedRemoved(scope, dryRun: dryRun);
    final reversal = _auditor.reverse(
      manifest,
      scope.root.fileSystem,
      owners: owners,
      force: force,
      dryRun: dryRun,
    );
    _report(reversal.entries, dryRun: dryRun);
    if (!dryRun) deleteEmptyDirectories(reversal.entries, scope, _logger);
    if (reversal.entries.isEmpty && only == null) {
      _logger.info('Nothing to remove for the selected harnesses.');
    }
    if (!full && hasShared) _reportSharedKept(scope);
    _reportNextStep(reversal.entries, dryRun: dryRun);

    final saved = dryRun || store.save(from: manifest, to: reversal.manifest);
    final anyFailed = reversal.entries.any(
      (entry) => entry.outcome == ReverseOutcome.failed,
    );
    return !saved || anyFailed ? ExitCode.ioError.code : ExitCode.success.code;
  }

  /// Deletes [manifest], if there is one, since it records nothing this
  /// version can read and so nothing it can take back, and says why.
  int _deleteUnreadable(File manifest) {
    if (!manifest.existsSync()) return ExitCode.success.code;

    final path = manifest.path;
    try {
      manifest.deleteSync();
      _logger.info(
        'Deleted $path, which records nothing this version of vgv_ai can '
        'read, so the files it recorded were left in place.',
      );
      return ExitCode.success.code;
    } on FileSystemException catch (error) {
      _logger.err(
        'Could not delete $path, which records nothing this version of '
        'vgv_ai can read: ${error.description}',
      );
      return ExitCode.ioError.code;
    }
  }

  /// Says there is nothing to remove for each of [harnesses], which VGV
  /// never configured.
  void _reportUnconfigured(Set<Harness> harnesses) {
    for (final harness in harnesses) {
      _logger.info(
        'Nothing to remove for ${harness.displayName}: VGV AI CLI has not '
        'configured it.',
      );
    }
  }

  /// What every harness in [scope] shares: the skills, and in a project the
  /// plugin files copied beside them.
  static String _shared(Scope scope) => switch (scope) {
    UserScope() => 'skills in ${scope.skillsRoot.path}',
    ProjectScope(:final pluginsDirectory) =>
      'skills in ${scope.skillsRoot.path} and the plugin files in '
          '${pluginsDirectory.path}',
  };

  /// The command that removes everything VGV installed in [scope].
  static String _uninstallAll(Scope scope) => switch (scope) {
    UserScope() => 'vgv_ai uninstall',
    ProjectScope(:final root) =>
      'vgv_ai uninstall --${ProjectSelection.projectFlag} '
          '${_quoted(root.path)}',
  };

  /// [value] as one single-quoted shell word, so a path with spaces still
  /// copies as one argument.
  static String _quoted(String value) => "'${value.replaceAll("'", r"'\''")}'";

  /// Says what every harness in [scope] shares is removed, or, for a
  /// [dryRun], would be, and why.
  void _reportSharedRemoved(Scope scope, {required bool dryRun}) {
    _logger.info(
      'The ${_shared(scope)} were installed by VGV AI CLI and are shared by '
      'all your coding agents, so they '
      '${dryRun ? 'would be' : 'are being'} removed.',
    );
  }

  /// Says what every harness in [scope] shares was kept, and how to remove
  /// it.
  void _reportSharedKept(Scope scope) {
    _logger.info(
      'Kept the ${_shared(scope)}, since your other coding agents still read '
      'them. Run ${lightCyan.wrap(_uninstallAll(scope))} with no harness '
      'flags to remove them.',
    );
  }

  /// Says what to do next when reversing [entries] took something of VGV's
  /// out of a file, or, for a [dryRun], would have.
  void _reportNextStep(List<ReversedEntry> entries, {required bool dryRun}) {
    if (!entries.any((entry) => _changed.contains(entry.outcome))) return;

    _logger.info(
      dryRun
          ? '\n${lightYellow.wrap('--check')} so nothing was removed.'
          : '\nRestart your coding agents to pick up the changes.',
    );
  }

  /// Reports what reversing each of [entries] did, and what [dryRun] means
  /// for the files.
  void _report(List<ReversedEntry> entries, {required bool dryRun}) {
    for (final ReversedEntry(:entry, :outcome, :error) in entries) {
      final path = entry.path;
      switch (outcome) {
        case ReverseOutcome.failed:
          _logger.err('Could not update $path: $error');
        case ReverseOutcome.unparseable:
          _logger.warn('Left $path alone because it could not be parsed.');
        case ReverseOutcome.missing:
          _logger.detail('$path was already gone');
        // A dry run exists to show what would be removed, so its paths are
        // always printed.
        case ReverseOutcome.removed || ReverseOutcome.partial when dryRun:
          _logger.info('Would remove $path');
        case ReverseOutcome.removed || ReverseOutcome.partial:
          _logger.detail('Removed $path');
        // Reported with the other kept changes below.
        case ReverseOutcome.skipped:
      }
    }

    final kept = entries.where((entry) => _kept.contains(entry.outcome));
    for (final ReversedEntry(:entry) in kept) {
      _logger.warn('Kept your changes in ${entry.path}');
    }
    if (kept.isNotEmpty) {
      _logger.info('Pass ${lightCyan.wrap('--force')} to remove them too.');
    }
  }
}
