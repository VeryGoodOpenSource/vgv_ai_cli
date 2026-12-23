# vgv_ai_cli

![coverage][coverage_badge]
[![style: very good analysis][very_good_analysis_badge]][very_good_analysis_link]
[![License: MIT][license_badge]][license_link]

`vgv_ai` configures the Very Good AI tooling for the coding agents on your
machine. It installs the skills, agents, MCP servers, and hooks from the VGV
Claude Code plugins into every agent it supports, checks that they stay
current, and removes them again without touching your own configuration.

## Installation

### Homebrew

On macOS and Linux, install the prebuilt executable from the
[Very Good Open Source tap](https://github.com/VeryGoodOpenSource/homebrew-tap):

```sh
brew install verygoodopensource/tap/vgv_ai
```

Naming the formula in full taps the repository and
[trusts](https://docs.brew.sh/Tap-Trust) only that formula. Upgrade with
`brew upgrade vgv_ai`.

### Install script

The script downloads the prebuilt executable for your platform from the latest
GitHub release, checks it against its published SHA-256, and installs it to
`~/.local/bin`. It needs no Dart SDK, but it looks up the latest release with
`git`.

```sh
curl -fsSL https://raw.githubusercontent.com/VeryGoodOpenSource/vgv_ai_cli/main/tool/install.sh | bash
```

Set `VGV_AI_VERSION` to install a specific version, such as `0.1.0`, and
`VGV_AI_INSTALL_DIR` to install somewhere else. Rerun the script to upgrade.

### pub

`vgv_ai` is also a Dart package. You need the
[Dart SDK](https://dart.dev/get-dart) 3.14 or later.

```sh
dart pub global activate vgv_ai_cli
```

Either way puts the `vgv_ai` executable on your path. Run `vgv_ai --help` to
confirm that it's installed. Plugin resolution clones the VGV plugins, so `git`
has to be on your path too.

macOS and Linux are supported. On Windows, use WSL. The Codex, Copilot and
Antigravity hooks are `#!/bin/bash` scripts that call `jq`, so `jq` has to be
on your path. Native Windows, including Git Bash, is untested: `vgv_ai` builds
paths with the host separator while those scripts expect POSIX ones.

## Supported harnesses

`vgv_ai` calls each coding agent a harness. The flag name is what you pass to
`--only` and `--[no-]<harness>`, and the config directory is where `vgv_ai`
writes that harness's files, relative to your home directory. The minimum
version is the oldest one that reads everything this release of `vgv_ai`
writes for that harness. `install` warns about an older one and still
configures it, and `doctor` reports it as a step to fix.

| Flag          | Harness                                | Executable | Config directory     | Minimum version |
| ------------- | -------------------------------------- | ---------- | -------------------- | --------------- |
| `claude`      | [Claude Code](docs/claude.md)          | `claude`   | `~/.claude`          | 2.0.12          |
| `gemini`      | [Gemini CLI](docs/gemini.md)           | `gemini`   | `~/.gemini`          | 0.35.0          |
| `codex`       | [Codex](docs/codex.md)                 | `codex`    | `~/.codex`           | 0.124.0         |
| `opencode`    | [OpenCode](docs/opencode.md)           | `opencode` | `~/.config/opencode` | 1.1.50          |
| `pi`          | [Pi](docs/pi.md)                       | `pi`       | `~/.pi/agent`        | 0.54.0          |
| `copilot`     | [GitHub Copilot CLI](docs/copilot.md)  | `copilot`  | `~/.copilot`         | 1.0.11          |
| `antigravity` | [Antigravity CLI](docs/antigravity.md) | `agy`      | `~/.gemini/config`   | 1.2.0           |

Claude Code installs the VGV plugins natively, so `vgv_ai` only points it at
the VGV marketplace. Gemini CLI, Codex, OpenCode, Pi, and GitHub Copilot CLI
share one copy of the skills in `~/.agents/skills`. Antigravity CLI keeps its
own copy inside its plugin.

Each harness has its own page in [`docs`](docs/README.md), covering what
`install` writes there and any setup the harness needs, such as running agent
skills from Copilot in VS Code.

## Commands

`vgv_ai` has four commands.

### install

`install` writes the Very Good AI tooling into the config of each harness you
select. By default, it configures every supported harness that it finds
installed on your machine.

```sh
# Configure every detected harness
vgv_ai install

# Preview what would be written, without writing anything
vgv_ai install --check

# Configure only some harnesses, whether or not they're detected, or skip one
vgv_ai install --only codex --only gemini
vgv_ai install --no-claude

# Also overwrite your values that conflict with the ones install writes
vgv_ai install --force

# Install just the VGV plugins you name, instead of choosing them
vgv_ai install --plugin vgv-wingspan
```

`install` reads the pinned plugins from the Claude Code plugin cache when it
holds the pinned version, and otherwise clones them into `~/.vgv_ai/plugins`.
It records every file and key it writes in `~/.vgv_ai/manifest.json`, which is
how `doctor` and `uninstall` tell what's yours from what's VGV's. Beside them, it
records the tag of each plugin and a SHA-256 of its files, so a later run can
tell whether a plugin still holds what it was installed from, even when its tag
was moved.

- **Your settings:** settings files such as `~/.gemini/settings.json` are
  merged, not replaced. Without `--force`, a value you set is kept, and
  `install` warns you about it. TOML files keep their comments and layout,
  unless `--force` needs to rewrite one.
- **Instructions:** files such as `~/.codex/AGENTS.md` get a section between
  VGV's markers, and the rest of the file stays yours.
- **VGV's files:** agents, commands, skills, and hook scripts belong to VGV and
  are written whole. A file you edited since `install` wrote it, or one at the
  same path that `install` didn't write, is kept unless you pass `--force`.
- **Selection:** `--only` and `--no-<harness>` can't be combined.
- **Plugins:** pass `--plugin` once per plugin to name the ones you want.
  Without it, `install` run in a terminal asks which plugins to install,
  starting from the ones it installed before, or every pinned one the first
  time; run any other way, such as in CI, it installs every pinned plugin.
  What a previous `install` wrote for the plugins you leave out stays where
  it is; `uninstall` removes that.
- **Plugin files:** skills and agents that point at files elsewhere in their
  plugin, such as references and scripts, point at the plugin where `install`
  found it, in `~/.vgv_ai/plugins` or the Claude Code plugin cache. Nothing is
  copied. If Claude Code drops its copy, those paths break until you run
  `install` again, and `doctor` reports the files as outdated. If
  `~/.vgv_ai/plugins` is cleared, `doctor` and `install` fetch it again to
  the same place.

#### Into a project

`install --project [dir]` writes the tooling into a repository instead of your
home directory, so a team can commit one setup that every contributor, CI job,
and bot that reads the repository shares. `dir` defaults to the working
directory.

```sh
# Configure every harness for the repository you're in
vgv_ai install --project

# Configure some harnesses for another repository
vgv_ai install --project ../my_app --only codex --only gemini
```

Every harness is configured, whether or not it's installed on your machine,
since whoever clones the repository may use any of them. `--only` and
`--no-<harness>` narrow the set. Each harness gets the files it reads in a
repository:

| Harness     | Files                                                                  |
| ----------- | ---------------------------------------------------------------------- |
| Claude Code | `.claude/settings.json`, enabling the VGV plugins from the marketplace |
| Gemini      | `.gemini/settings.json`, `.gemini/agents/`, `.gemini/commands/`        |
| Codex       | `.codex/agents/`                                                       |
| OpenCode    | `.opencode/agents/`, `.opencode/commands/`                             |
| Pi          | `.pi/prompts/`                                                         |
| Copilot     | `.github/agents/`                                                      |
| Antigravity | `.agents/plugins/vgv/`, a workspace plugin holding the agents          |

Every harness but Claude Code reads the skills from `.agents/skills`. The
plugin files those skills and agents point at, such as references and scripts,
are copied to `.vgv_ai/plugins/<plugin>@<tag>/`. Every path `install` writes
into a file is relative to the repository root, so the setup works on any
clone, as long as the agent starts at the root. Nothing is written to your home
directory, apart from the plugins `install` clones into `~/.vgv_ai/plugins`.

- **Instructions:** `install --project` never writes the repository's
  `AGENTS.md` or any other instructions file. Gemini's settings point it at
  `AGENTS.md`, which it reads as written.
- **Trust:** Codex and Pi load a repository's files only once you trust the
  project, and Gemini too when its folder trust is on. `install` reminds you.
- **Reruns:** `.vgv_ai/manifest.json` records what `install --project` wrote,
  and the tag and content hash of each plugin it was written from.
  A rerun that covers every harness and plugin it records also removes what
  it no longer writes, such as the copy of a plugin from its previous tag. A
  file you changed is kept and becomes yours.
- **Doctor:** `doctor --project [dir]` checks the repository against that
  manifest and exits non-zero on drift, so CI can gate on it. See
  [doctor](#doctor).
- **Uninstall:** `uninstall --project [dir]` takes back what that manifest
  records, plugin copies included. See [uninstall](#uninstall).
- **CI:** outside a terminal it never prompts, installs every pinned plugin,
  and exits 0, warning about what it skipped.

Not installed yet, each tracked as part of
[#136](https://github.com/VeryGoodOpenSource/vgv_ai_cli/issues/136):

- Hooks and MCP servers
  ([#140](https://github.com/VeryGoodOpenSource/vgv_ai_cli/issues/140)).
- Failing on anything it can't translate
  ([#141](https://github.com/VeryGoodOpenSource/vgv_ai_cli/issues/141)).

### doctor

`doctor` checks that the Very Good AI tooling `install` wrote is still there,
unchanged, and current with this version of `vgv_ai`. It never changes your
harness config or the manifest.

```sh
# Check every harness
vgv_ai doctor

# Check only some harnesses, or skip one
vgv_ai doctor --only codex --only gemini
vgv_ai doctor --no-claude
```

For each harness, `doctor` reports the files and keys that are missing, were
changed since, or differ from what this version installs. It also compares the
plugin versions each harness was installed from with the ones this version
pins, notes a pinned plugin a harness wasn't installed from, suggests
configuring a harness that's installed but not configured, and warns about a
configured harness that's no longer installed. It reports a harness older
than its [minimum version](#supported-harnesses) as a problem only updating it
fixes, and warns when it can't read a harness's version.

Every problem comes with the `install` command that fixes it, and the report
ends with one command that fixes everything `install` can, such as
`vgv_ai install --only gemini --only codex`. That command includes `--force`
only when changed files need restoring, and then `--force` applies to every
harness it names.

To check whether files are current, `doctor` resolves the plugins the same way
`install` does, so it may clone them into `~/.vgv_ai/plugins`.

#### In a project

`doctor --project [dir]` checks a repository that
[`install --project`](#into-a-project) set up, against its
`.vgv_ai/manifest.json`. `dir` defaults to the working directory.

```sh
# Check the repository you're in, such as in CI
vgv_ai doctor --project

# Check some harnesses of another repository
vgv_ai doctor --project ../my_app --only codex
```

It reports every file `install --project` wrote that is missing, was changed,
or differs from what this version installs, the plugin copies under
`.vgv_ai/plugins` included. For each plugin, it also checks that the tag the
manifest records is the pinned one, and that its content hash matches the
copy that tag resolves to now, which catches a moved tag. Since whoever clones
the repository may use any harness, it doesn't check which harnesses are
installed on your machine.

It exits non-zero when anything has drifted, when the plugins can't be
resolved to check against, or when the manifest records nothing, so a CI step
running it fails until someone runs the fix it prints, such as
`vgv_ai install --only codex --force --project '/path/to/my_app'`, and commits
the result.

### uninstall

`uninstall` removes only what `~/.vgv_ai/manifest.json` records that `install`
wrote, so your own files, keys, comments, and sections stay.

```sh
# Remove the tooling from every harness
vgv_ai uninstall

# Preview what would be removed, without removing anything
vgv_ai uninstall --check

# Remove the tooling from only some harnesses, or keep one
vgv_ai uninstall --only codex --only gemini
vgv_ai uninstall --no-claude

# Also remove what you changed since install
vgv_ai uninstall --force

# Remove what install --project wrote to a repository
vgv_ai uninstall --project
vgv_ai uninstall --project ../my_app --only codex
```

- **Selection:** the harnesses come from the manifest, not from what's
  installed, so you can clean up an agent you've already removed.
  `--only` and `--no-<harness>` can't be combined.
- **Shared skills:** the skills in `~/.agents/skills` are shared by every
  agent, so they're removed only when every harness the manifest records is.
  A partial run keeps them and tells you how to remove them.
- **Your changes:** without `--force`, a file, key, or section you changed
  since `install` is kept, and a warning names it.
- **Directories:** empty directories left behind are removed, but
  `~/.agents/skills` and each harness's config directory, such as `~/.codex`,
  stay.
- **Manifest:** it keeps whatever is left to remove, and it's deleted once
  nothing is. `--check` changes nothing, not even the manifest.
- **Projects:** `--project [dir]` works on the repository at `dir`, or the
  working directory, and its `.vgv_ai/manifest.json` instead of your home.
  The skills in `.agents/skills` and the plugin files in `.vgv_ai/plugins`
  go only with the last harness, empty directories go up to the repository
  root, and `.vgv_ai` goes once it holds nothing. Files the manifest doesn't
  record, such as the repository's `AGENTS.md`, are never touched.

### update

`update` checks pub.dev for a newer version of `vgv_ai`. It takes no flags.

```sh
vgv_ai update
```

When you installed with pub, it updates `vgv_ai` itself. Otherwise it prints
the command that updates your installation: `brew upgrade vgv_ai` for Homebrew,
or the install script for a prebuilt binary.

Every other command also checks for a newer version when it finishes, and
prints the same command when there is one.

## Global options

These options work without a command:

```sh
# Show the version
vgv_ai --version

# Show usage help, for vgv_ai or for one command
vgv_ai --help
vgv_ai install --help

# Log every step, including the shell commands vgv_ai runs
vgv_ai install --verbose
```

## Shell completion

```sh
vgv_ai install-completion-files
```

Installs shell completion for bash and zsh. Remove it again with
`vgv_ai uninstall-completion-files`.

## Contributing

To work on `vgv_ai`, see the
[contributing guide](../../CONTRIBUTING.md).

[coverage_badge]: coverage_badge.svg
[license_badge]: https://img.shields.io/badge/license-MIT-blue.svg
[license_link]: https://opensource.org/licenses/MIT
[very_good_analysis_badge]: https://img.shields.io/badge/style-very_good_analysis-B22C89.svg
[very_good_analysis_link]: https://pub.dev/packages/very_good_analysis
