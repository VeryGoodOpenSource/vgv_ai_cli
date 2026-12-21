import 'package:equatable/equatable.dart';
import 'package:vgv_ai_cli/src/model/plugin_directory.dart';

/// {@template plugin_snapshot}
/// Which copy of a plugin a harness's files were written from: the tag it
/// was pinned to, and a hash of the files it held.
///
/// The tag alone does not pin the content: a tag can be moved, and a plugin
/// read from the Claude Code cache holds whatever its default branch was
/// when it was fetched. Two snapshots with the same [sha256] were written
/// from the same files, so a rerun from them writes the same thing.
/// {@endtemplate}
class const PluginSnapshot({
  /// The tag the plugin was pinned to.
  required final String tag,

  /// The SHA-256 of the plugin's files, as `PluginDirectory.sha256` hashes
  /// them.
  required final String sha256,
}) extends Equatable {
  /// {@macro plugin_snapshot}
  this;

  /// {@macro plugin_snapshot}
  ///
  /// Takes both from where [directory] was resolved.
  new of(PluginDirectory directory)
    : this(tag: directory.plugin.gitRef, sha256: directory.sha256);

  /// Decodes what [toJson] writes, or returns null when [json] is not one.
  static PluginSnapshot? fromJson(Object? json) => switch (json) {
    {'tag': final String tag, 'sha256': final String sha256} => PluginSnapshot(
      tag: tag,
      sha256: sha256,
    ),
    _ => null,
  };

  /// The snapshot as [fromJson] reads it.
  Map<String, Object?> toJson() => {'tag': tag, 'sha256': sha256};

  @override
  List<Object?> get props => [tag, sha256];
}
