# vgv_ai_cli

Rules for the `vgv_ai` CLI. The [root AGENTS.md](../../AGENTS.md) holds what applies to the whole repo. Paths below are relative to this package unless noted.

## Commands

Run these from `packages/vgv_ai_cli`.

```bash
# Run a single test file
dart run test test/src/commands/update_command_test.dart

# Run tests by name (--plain-name matches substrings, so this runs both
# 'handles pub update errors' and 'handles pub update process errors')
dart run test --plain-name 'handles pub update'

# Run the CLI from source
dart run bin/vgv_ai.dart --help
```

## Architecture

### Command Runner Pattern

Entry point: `bin/vgv_ai.dart` → `VgvAiCliCommandRunner` (`lib/src/command_runner.dart`), which extends `CompletionCommandRunner<int>` from `cli_completion`, so shell completion is built in.

All commands are `Command<int>` subclasses in `lib/src/commands/`, exported from `commands.dart`, and return the `int` from a `mason_logger` `ExitCode` (e.g. `ExitCode.success.code`). `main` in `bin/vgv_ai.dart` passes the runner's result to `_flushThenExit`.

The runner owns three cross-cutting behaviors that individual commands do not repeat:

- **Dependency injection.** `Logger` (mason_logger), `PubUpdater` and `Installation` are constructor parameters with real defaults. `Installation.current` reads `Platform.resolvedExecutable`: `dart` means pub, a `Cellar` path means Homebrew, anything else the install script, and only pub lets `update` update in place. Commands receive the `Logger` from the runner rather than creating one. This is what makes the whole CLI testable.
- **Error handling.** `FormatException` and `UsageException` are caught in `run()` and converted to `ExitCode.usage.code` with usage output. Commands do not handle these themselves.
- **Update check.** After every command except `update`, `_checkForUpdates()` compares `packageVersion` against pub.dev and prints an upgrade prompt. The `completion` command is fast-tracked and skips this entirely.

### Layers

Under `lib/src/`, each folder is one layer, and the rule for where a type lives is:

- `model/` holds only the types two or more feature layers share: `Harness`, `PlannedChange` with `ChangeMode` and `DocumentFormat`, `InstallManifest` with its entries and the `InstalledPlugin`s, with their `PluginSnapshot`s, it was written from, `Contribution` with the `Drift` and `Subtraction` its methods return, `Scope` with `UserScope` and `ProjectScope`, the one answer to where an install goes and how its files spell a path, `PluginDirectory`, and `DocumentCodec`, the one definition of how documents are decoded and compared. A value a shared type returns lives beside it, even when only one feature reads it. It imports nothing else under `src/`.
- `document/` edits config text through `TomlText` and `MarkdownText`, and writes files safely through the `File` extensions. It imports `model/`.
- `detect/`, `resolve/`, `translate/`, `reconcile/` and `manifest/` are the features: finding the installed harnesses, fetching and parsing the pinned plugins, turning the plugins into each harness's files, applying planned changes, and verifying or reversing what the manifest records. Each imports `model/` and `document/`, never another feature.
- `<feature>/model/` holds every type the feature itself defines, its public results and the values it passes between its own steps alike, one class per file, exported from `<feature>/model/model.dart`. A status enum lives in the file of the result it describes, as `ReverseOutcome` does beside `ReversedEntry` and `ChangeOutcome` beside `AppliedChange`. A service such as `Reconciler` takes the `DocumentCodec` through its constructor, while a value type such as `TomlText` uses the default. The classes that do the work sit at the feature's root.
- `commands/` orchestrate the features and own persistence and reporting. `install` loads and saves the manifest through `ManifestStore`, while `Reconciler.apply` and `ManifestAuditor.reverse` take the manifest and return it updated.
- A command big enough to define its own types gets a folder, `commands/<command>/`, with those types in `commands/<command>/model/` under the same rules as `<feature>/model/`. `doctor` is the example: `Finding`, `ReportSection` and `ContentPlan` describe its report and nothing else reads them. Helpers several commands share, such as `HarnessSelection` and `userHome`, sit at the root of `commands/`.

Each layer has a barrel, such as `model/model.dart`, `document/document.dart` or `manifest/manifest.dart`. A file imports another layer through its barrel, and imports a file in its own folder directly.

A result with one status enum, such as `EntryHealth` or `ReversedEntry`, is built only through a constructor per verdict, so a field that means something for one verdict cannot be set on another. A shape that would be a record or a `Map` becomes a class or an extension type, and a map appears only at the boundary that needs one, through `toJson` or `toMap`.

### Adding a command

1. Create `lib/src/commands/<name>_command.dart` with a `Command<int>` subclass taking `required this._logger`.
2. Export it from `lib/src/commands/commands.dart`.
3. `addCommand(...)` it in the `VgvAiCliCommandRunner` constructor.

### Adding a harness

`translate/` keeps what every harness shares at its root: `Translator`, the `HarnessTranslator` base, the brick helpers (`AgentsBrick`, `AgentsVars`, `renderedChange`) and `HookScripts`. Everything that belongs to one harness sits in `translate/translators/`, and `test/src/translate/` mirrors that layout.

1. Add the value to `Harness` in `lib/src/model/harness.dart`.
2. Add its boolean var to both `bricks/user_config/brick.yaml` and `bricks/project_config/brick.yaml`, give it its user-level templates in `bricks/user_config/` and any project-level ones in `bricks/project_config/`, and regenerate the bundles with `tool/generate_bundles.sh` from the repo root.
3. Create `lib/src/translate/translators/<harness>_translator.dart` with a `HarnessTranslator` subclass, plus a `<harness>_compat.dart` beside it if its hooks need one.
4. Export them from `translators/translators.dart` and add the translator to `harnessTranslators` in `translators/harness_translators.dart`.
5. Test them under `test/src/translate/translators/`.

[ADDING_A_HARNESS.md](../../ADDING_A_HARNESS.md) walks through each step, with the brick layout, the hook machinery, and every existing test a new harness has to be added to.

### Generated version file

`lib/src/version.dart` carries the version release-please writes. **Never edit it by hand**, and never bump a version by hand either. See [Releases](../../AGENTS.md#releases) in the root AGENTS.md.

## Testing

- Tests exercise commands **through** `VgvAiCliCommandRunner.run(['update'])` rather than instantiating the `Command` directly, so argument parsing and the runner's error handling are covered too.
- `test/helpers/command_helper.dart` holds `TestRunner`, the mocked `Logger`, `Progress` and `PubUpdater` every command test shares, already stubbed. Go through its `run`/`build` instead of constructing a `VgvAiCliCommandRunner` in the test, and re-stub a mock only where a test needs a different answer.
- Assertions verify logger calls (`verify(() => logger.info(...)).called(1)`) alongside the exit code.
