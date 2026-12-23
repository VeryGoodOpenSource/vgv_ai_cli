import 'package:vgv_ai_cli/src/commands/doctor/model/finding.dart';
import 'package:vgv_ai_cli/src/model/model.dart';
import 'package:vgv_ai_plugins/vgv_ai_plugins.dart';

/// {@template copy_status}
/// How the copy of a plugin a project was installed from compares with the
/// copy this CLI pins.
/// {@endtemplate}
enum CopyStatus {
  /// The tag matches the pin, and the content hash matches the copy the
  /// pin resolves to, or that copy could not be resolved to compare.
  current,

  /// The manifest records no tag or content hash for the plugin.
  unrecorded,

  /// The plugin was installed from a tag other than the pinned one.
  retagged,

  /// The plugin was installed from the pinned tag, but from files that hash
  /// differently from the ones it resolves to now, such as after the tag
  /// was moved.
  changed,
}

/// {@template plugin_copy}
/// A pinned [plugin] and the [PluginSnapshot] a project was installed from.
/// {@endtemplate}
class const PluginCopy._({
  /// The plugin as this CLI pins it.
  required final PluginRef plugin,

  /// How [recorded] compares with the pin.
  required final CopyStatus status,

  /// The snapshot the manifest records, or null when it records none.
  final PluginSnapshot? recorded,
}) {
  /// {@macro plugin_copy}
  ///
  /// Compares [recorded] with the tag [plugin] is pinned to, and with
  /// [resolved], the content hash of the copy that tag resolves to now, or
  /// null when it could not be resolved.
  factory of(
    PluginRef plugin, {
    required PluginSnapshot? recorded,
    required String? resolved,
  }) => PluginCopy._(
    plugin: plugin,
    recorded: recorded,
    status: switch (recorded) {
      null => CopyStatus.unrecorded,
      PluginSnapshot(:final tag) when tag != plugin.gitRef =>
        CopyStatus.retagged,
      PluginSnapshot(:final sha256)
          when resolved != null && sha256 != resolved =>
        CopyStatus.changed,
      PluginSnapshot() => CopyStatus.current,
    },
  );

  /// What the report says about this copy, or null when nothing is wrong.
  Finding? get finding {
    final name = plugin.name;
    final pinned = plugin.gitRef;
    return switch (status) {
      CopyStatus.current => null,
      CopyStatus.unrecorded => Finding.warning(
        '$name has no tag or content hash recorded, so its copy was not '
        'checked',
      ),
      CopyStatus.retagged => Finding.stale(
        '$name installed from tag ${recorded?.tag}, $pinned pinned',
      ),
      CopyStatus.changed => Finding.stale(
        '$name changed since install: its files no longer hash to what '
        '$pinned resolves to',
      ),
    };
  }
}
