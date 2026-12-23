import 'package:collection/collection.dart';
import 'package:vgv_ai_cli/src/commands/project_selection.dart';
import 'package:vgv_ai_cli/src/model/model.dart';
import 'package:vgv_ai_plugins/vgv_ai_plugins.dart';

/// {@template fix_command}
/// The `install` command that fixes what `doctor` found in [harnesses].
/// {@endtemplate}
class const FixCommand({
  /// The harnesses to install.
  required final Set<Harness> harnesses,

  /// Whether VGV's values must replace ones changed since install.
  final bool force = false,

  /// The plugins to install, or empty to pass no `--plugin`, which installs
  /// every pinned one outside a terminal and pre-selects them all in one.
  ///
  /// Named so the fix cannot install a plugin the user left out of a
  /// harness with `install --plugin`.
  final Set<String> plugins = const {},

  /// The project directory to install into, or null for the user's home.
  final String? project,
}) {
  /// {@macro fix_command}
  this;

  /// One command that does what every one of [fixes] does, or null when
  /// there are none, or when they install different plugins and so cannot
  /// be said in one command.
  ///
  /// Every fix of one `doctor` run installs into the same place, so the
  /// project is taken from the first.
  static FixCommand? combine(Iterable<FixCommand?> fixes) {
    final all = fixes.nonNulls.toList();
    if (all.isEmpty) return null;

    final plugins = EqualitySet<Set<String>>(const SetEquality())
      ..addAll(all.map((fix) => fix.plugins));
    if (plugins.length > 1) return null;

    return FixCommand(
      harnesses: {for (final fix in all) ...fix.harnesses},
      force: all.any((fix) => fix.force),
      plugins: plugins.single,
      project: all.first.project,
    );
  }

  /// The project, last, since `--project` takes its directory after the
  /// options.
  @override
  String toString() => [
    'vgv_ai install',
    for (final harness in Harness.values)
      if (harnesses.contains(harness)) '--only ${harness.name}',
    for (final plugin in vgvPlugins)
      if (plugins.contains(plugin.name)) '--plugin ${plugin.name}',
    if (force) '--force',
    if (project case final project?) ProjectSelection.argument(project),
  ].join(' ');
}
