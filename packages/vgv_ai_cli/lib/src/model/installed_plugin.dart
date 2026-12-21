import 'package:equatable/equatable.dart';
import 'package:vgv_ai_cli/src/model/harness.dart';
import 'package:vgv_ai_cli/src/model/plugin_snapshot.dart';

/// {@template installed_plugin}
/// One plugin a harness's files were written from.
///
/// Recorded per harness rather than per home, since `install --plugin` can
/// leave a plugin out of one harness while another is installed from it.
/// {@endtemplate}
class const InstalledPlugin({
  /// The harness whose files were written from the plugin.
  required final Harness harness,

  /// The plugin's name, such as `vgv-wingspan`.
  required final String name,

  /// The plugin version the files were written from.
  required final String version,

  /// The copy the files were written from, or null when a version of
  /// vgv_ai that did not record one wrote them.
  final PluginSnapshot? snapshot,
}) extends Equatable {
  /// {@macro installed_plugin}
  this;

  @override
  List<Object?> get props => [harness, name, version, snapshot];
}
