# vgv_ai_plugins

Rules for `vgv_ai_plugins`. The [root AGENTS.md](../../AGENTS.md) holds what applies to the whole repo. Paths below are relative to this package unless noted.

## Pinned plugins

The pinned plugins in `vgvPlugins` (`lib/src/plugin_ref.dart`) are bumped by `.github/workflows/bot_bump_plugin_pins.yaml`, which runs `tool/bump_plugin_pins.dart`. The tool rewrites the `version` and `gitRef` lines of each `PluginRef(...)` block in place, so keep that shape when editing the file by hand.
