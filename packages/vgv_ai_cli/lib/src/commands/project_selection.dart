import 'package:args/command_runner.dart';
import 'package:collection/collection.dart';
import 'package:file/file.dart';
import 'package:vgv_ai_cli/src/model/model.dart';

/// {@template project_selection}
/// The `--project [<dir>]` option of a command that works on either the
/// user's home or one project.
///
/// The directory comes after the options, since a flag that takes an
/// optional value would swallow the next option.
/// {@endtemplate}
mixin ProjectSelection on Command<int> {
  /// The flag that works on a project instead of the user's home.
  static const String projectFlag = 'project';

  /// `--project` with [directory] as one single-quoted shell word, so a
  /// suggested command naming a path with spaces still copies as one
  /// argument.
  static String argument(String directory) =>
      "--$projectFlag '${directory.replaceAll("'", r"'\''")}'";

  /// Adds the flag, with [help] saying what it does.
  void addProjectOption(String help) {
    argParser.addFlag(projectFlag, help: help, negatable: false);
  }

  @override
  String get invocation => '${super.invocation} [--$projectFlag [<dir>]]';

  /// Where this run works: the project `--project` names, resolved against
  /// [workingDirectory], or the user's [home]. [action] finishes the hint
  /// for a directory passed without `--project`, such as `install into`.
  ///
  /// Throws a [UsageException] for a directory without `--project`, more
  /// than one directory, one that does not exist, or [home] itself.
  Scope selectScope(
    Directory home, {
    required Directory workingDirectory,
    required String action,
  }) {
    final rest = argResults!.rest;
    if (argResults![projectFlag] != true) {
      if (rest.isNotEmpty) {
        usageException(
          'Unexpected argument "${rest.first}". Pass --$projectFlag to '
          '$action a directory.',
        );
      }
      return UserScope(home);
    }

    if (rest.length > 1) {
      usageException('--$projectFlag takes one directory, not ${rest.length}.');
    }
    final path = workingDirectory.fileSystem.path;
    final project = workingDirectory.fileSystem.directory(
      path.normalize(path.join(workingDirectory.path, rest.firstOrNull ?? '')),
    );
    if (!project.existsSync()) {
      usageException('${project.path} is not a directory.');
    }
    // A project rooted at home would share the user install's manifest and
    // skills, so working on it would work on the user install.
    if (home.existsSync() &&
        path.equals(
          project.resolveSymbolicLinksSync(),
          home.resolveSymbolicLinksSync(),
        )) {
      usageException(
        '${project.path} is your home directory. Pass --$projectFlag a '
        'repository instead.',
      );
    }
    return ProjectScope(project);
  }
}
