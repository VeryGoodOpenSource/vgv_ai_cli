import 'dart:convert';
import 'dart:io';

/// {@template hook_run}
/// What a hook script did when run once.
/// {@endtemplate}
class const HookRun({
  /// The code the script exited with.
  required final int exitCode,

  /// What the script wrote to stdout.
  required final String stdout,

  /// What the script wrote to stderr.
  required final String stderr,
}) {
  /// {@macro hook_run}
  this;

  /// What [process] did, once it has exited.
  static Future<HookRun> of(Process process) async {
    final stdout = process.stdout.transform(utf8.decoder).join();
    final stderr = process.stderr.transform(utf8.decoder).join();
    return HookRun(
      exitCode: await process.exitCode,
      stdout: await stdout,
      stderr: await stderr,
    );
  }
}

/// {@template logged_run}
/// One run a stub hook logged: the plugin root it was given and its payload.
/// {@endtemplate}
class const LoggedRun({
  /// The plugin root the stub was run with.
  required final String root,

  /// The payload the stub read from stdin.
  required final Map<String, Object?> payload,
}) {
  /// {@macro logged_run}
  this;

  /// Every run the stub logged to [log], in order.
  ///
  /// The stub writes each run as its root and payload separated by `\x1f`,
  /// and ends each run with `\x1e`.
  static List<LoggedRun> allIn(File log) => [
    for (final record in log.readAsStringSync().split('\x1e'))
      if (record.isNotEmpty)
        switch (record.split('\x1f')) {
          [final root, final payload] => LoggedRun(
            root: root,
            payload: jsonDecode(payload) as Map<String, Object?>,
          ),
          _ => throw StateError('malformed record: $record'),
        },
  ];
}
