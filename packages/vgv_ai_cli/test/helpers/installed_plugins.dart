import 'package:vgv_ai_cli/src/model/model.dart';
import 'package:vgv_ai_plugins/vgv_ai_plugins.dart';

/// Builds the plugins a harness was installed from.
extension HarnessPlugins on Harness {
  /// [plugin], installed for this harness at its pinned version.
  InstalledPlugin installed(PluginRef plugin) => InstalledPlugin(
    harness: this,
    name: plugin.name,
    version: plugin.version,
  );

  /// Every pinned plugin, installed for this harness at its pinned version.
  Set<InstalledPlugin> get pinned => {
    for (final plugin in vgvPlugins) installed(plugin),
  };

  /// Every pinned plugin installed for this harness, with [replacement] in
  /// place of the one of its name.
  Set<InstalledPlugin> pinnedWith(InstalledPlugin replacement) => {
    for (final plugin in pinned)
      if (plugin.name == replacement.name) replacement else plugin,
  };
}

/// Changes one part of an [InstalledPlugin].
extension InstalledPluginChanges on InstalledPlugin {
  /// This plugin, installed at [version] instead.
  InstalledPlugin at(String version) => InstalledPlugin(
    harness: harness,
    name: name,
    version: version,
    snapshot: snapshot,
  );

  /// This plugin, installed from [snapshot] instead.
  InstalledPlugin from(PluginSnapshot snapshot) => InstalledPlugin(
    harness: harness,
    name: name,
    version: version,
    snapshot: snapshot,
  );
}

/// Compares plugins by version alone.
extension InstalledPluginVersions on Iterable<InstalledPlugin> {
  /// These plugins without their snapshots.
  Set<InstalledPlugin> get withoutSnapshots => {
    for (final plugin in this)
      InstalledPlugin(
        harness: plugin.harness,
        name: plugin.name,
        version: plugin.version,
      ),
  };
}
