---
---
# brew(1) -- The Package Manager for Everywhere

## SYNOPSIS

`brew` `--version`  
`brew` *`command`* \[`--verbose`\|`-v`\] \[*`options`*\] \[*`formula`*\] ...

## DESCRIPTION

Homebrew is the easiest and most flexible way to install the UNIX tools Apple
didn't include with macOS. It can also install software not packaged for your
Linux distribution without requiring `sudo`.

Running `brew` with `sudo` trusts the Homebrew prefix owner and anyone else who
can modify Homebrew's code to run arbitrary code as root. They can modify `brew`
itself and the code it loads before command-specific checks or switching users.
This trust also applies to commands that only display information or
subsequently run as another account. Only use `sudo` if you trust those accounts
and any software you ask to run with elevated privileges.

## TERMINOLOGY

**formula**

: Homebrew package definition that builds from upstream sources

**cask**

: Homebrew package definition that installs pre-compiled binaries built and
  signed by upstream

**prefix**

: path in which Homebrew is installed, e.g. `/opt/homebrew` or
  `/home/linuxbrew/.linuxbrew`

**keg**

: installation destination directory of a given **formula** version, e.g.
  `/opt/homebrew/Cellar/foo/0.1`

**rack**

: directory containing one or more versioned **kegs**, e.g.
  `/opt/homebrew/Cellar/foo`

**keg-only**

: a **formula** is *keg-only* if it is not symlinked into Homebrew's prefix

**opt prefix**

: a symlink to the active version of a **keg**, e.g. `/opt/homebrew/opt/foo`

**Cellar**

: directory containing one or more named **racks**, e.g. `/opt/homebrew/Cellar`

**Caskroom**

: directory containing one or more named **casks**, e.g.
  `/opt/homebrew/Caskroom`

**external command**

: `brew` subcommand defined outside of the Homebrew/brew GitHub repository

**tap**

: directory (and usually Git repository) of **formulae**, **casks** and/or
  **external commands**

**bottle**

: pre-built **keg** poured into a **rack** of the **Cellar** instead of building
  from upstream sources

## ESSENTIAL COMMANDS

For the full command list, see the [COMMANDS](#commands) section.

With `--verbose` or `--debug`, many commands print extra debugging information.
Note that these options should only appear after a command.

Some command behaviour can be customised with environment variables; see the
[ENVIRONMENT](#environment) section.

### `install` *`formula`*

Install *`formula`*.

*`formula`* is usually the name of the formula to install, but it has other
syntaxes which are listed in the [SPECIFYING FORMULAE](#specifying-formulae)
section.

### `uninstall` *`formula`*

Uninstall *`formula`*.

### `list`

List all installed formulae.

### `search` \[*`text`*\|`/`*`text`*`/`\]

Perform a substring search of cask tokens and formula names for *`text`*. If
*`text`* is flanked by slashes, it is interpreted as a regular expression. The
search for *`text`* is extended online to `homebrew/core` and `homebrew/cask`.
If no search term is provided, all locally available formulae are listed.

## COMMANDS

### `adoptable-casks`

List candidates for `brew install --cask --adopt` on macOS.

The scan matches manually installed apps without downloading or verifying them.

### `alias` \[`--edit`\] \[*`alias`*\|*`alias`*=*`command`*\]

Show an alias's command. If no alias is given, print the whole list.

`--edit`

: Edit aliases in a text editor. Either one or all aliases may be opened at
  once. If the given alias doesn't exist it'll be pre-populated with a template.

### `analytics` \[*`subcommand`*\]

Control Homebrew's anonymous aggregate user behaviour analytics. Read more at
<https://docs.brew.sh/Analytics>.

`brew analytics` \[`state`\]

: Display the current state of Homebrew's analytics.

`brew analytics on`

: Turn Homebrew's analytics on.

`brew analytics off`

: Turn Homebrew's analytics off.

### `as-brew-user` *`command`* \[*`args`* ...\]

Run a Homebrew command as the owner of `HOMEBREW_PREFIX` on macOS or Linux.

Use this in administrative scripts and scheduled jobs to manage an existing
installation, including when no user is logged in.

Uses the owner's home and a clean environment, then loads `brew.env` for that
account. Changing users requires permission to use `sudo` or an already-root
process; running as the owner does not. When `sudo` is disabled or unavailable,
root can switch users directly.

When invoked with `sudo`, this command trusts the Homebrew prefix owner to run
arbitrary code as root: they can modify `brew` itself and the code it loads
before switching users. Only use `sudo` if you trust the prefix owner.

Use `brew as-brew-user install --yes` *`formula`* for unattended installation.
On macOS, use `as-console-user` to select the active desktop user instead.

### `as-console-user` *`command`* \[*`args`* ...\]

Run a Homebrew command as the user logged in to the macOS desktop.

Use this from administrative scripts when the desktop user manages Homebrew, for
example `brew as-console-user install --yes` *`formula`*. Fails if no supported
desktop user is logged in.

Uses the user's home and a clean environment, then loads `brew.env` for that
account. Uses `sudo` when enabled and available; root can also switch users when
`sudo` is disabled or unavailable.

When invoked with `sudo`, this command trusts the Homebrew prefix owner to run
arbitrary code as root: they can modify `brew` itself and the code it loads
before switching users. Only use `sudo` if you trust the prefix owner.

Use `as-brew-user` to select the installation's owner on macOS or Linux,
including when no user is logged in.

### `autoremove` \[`--dry-run`\]

Uninstall formulae that were only installed as a dependency of another formula
and are now no longer needed.

`-n`, `--dry-run`

: Show what would be uninstalled without uninstalling anything.

### `bundle` \[*`subcommand`*\]

Bundler for non-Ruby dependencies from Homebrew formulae, Homebrew casks, Mac
App Store dependencies, VSCode (and forks/variants) extensions, Go packages,
Cargo packages, uv tools, Flatpak packages, WinGet packages, Krew plugins and
npm packages.

Note: Flatpak support is only available on Linux.

`--file`

: Read from or write to the `Brewfile` from this location. Use `--file=-` to
  pipe to stdin/stdout.

`-g`, `--global`

: Read from or write to the `Brewfile` from `$HOMEBREW_BUNDLE_FILE_GLOBAL` (if
  set), `${XDG_CONFIG_HOME}/homebrew/Brewfile` (if `$XDG_CONFIG_HOME` is set),
  `~/.homebrew/Brewfile` or `~/.Brewfile` otherwise.

`brew bundle sh` \[`--check`\] \[`--no-secrets`\]

: Run your shell in a `brew bundle exec` environment.

`--install`

: Run `install` before starting the shell.

`--services`

: Temporarily start services while running the shell. Enabled by default if
  `$HOMEBREW_BUNDLE_SERVICES` is set.

`--check`

: Check that all dependencies in the Brewfile are installed before starting the
  shell. Enabled by default if `$HOMEBREW_BUNDLE_CHECK` is set.

`--no-secrets`

: Attempt to remove secrets from the environment before starting the shell.

`brew bundle remove` *`name`* \[...\]

: Remove entries that match `name` from your `Brewfile`. Use `--formula`,
  `--cask`, `--tap`, `--mas`, `--vscode`, `--go`, `--cargo`, `--uv`,
  `--flatpak`, `--winget`, `--krew` and `--npm` to remove only entries of the
  corresponding type. Passing `--formula` also removes matches against formula
  aliases and old formula names.

`--install`

: Run `install` before removing entries.

`--formula`

: Remove Homebrew formula entries, including matches against formula aliases and
  old names.

`--cask`

: Remove Homebrew cask entries.

`--tap`

: Remove Homebrew tap entries.

`--mas`

: Remove entries for Mac App Store dependencies.

`--vscode`

: Remove entries for VSCode (and forks/variants) extensions.

`--go`

: Remove entries for Go packages.

`--cargo`

: Remove entries for Cargo packages.

`--uv`

: Remove entries for uv tools.

`--flatpak`

: Remove entries for Flatpak packages. Note: Linux only.

`--winget`

: Remove entries for WinGet packages. Note: WSL only.

`--krew`

: Remove entries for Krew plugins.

`--npm`

: Remove entries for npm packages.

`brew bundle list`

: List all dependencies present in the `Brewfile`.

By default, only Homebrew formula dependencies are listed.

`--install`

: Run `install` before listing dependencies.

`--all`

: List all dependencies.

`--formula`

: List Homebrew formula dependencies.

`--cask`

: List Homebrew cask dependencies.

`--tap`

: List Homebrew tap dependencies.

`--mas`

: List Mac App Store dependencies.

`--vscode`

: List VSCode (and forks/variants) extensions.

`--go`

: List Go packages.

`--cargo`

: List Cargo packages.

`--uv`

: List uv tools.

`--flatpak`

: List Flatpak packages. Note: Linux only.

`--winget`

: List WinGet packages. Note: WSL only.

`--krew`

: List Krew plugins.

`--npm`

: List npm packages.

`brew bundle` \[`install`\|`upgrade`\]

: Install and upgrade (by default) all dependencies from the `Brewfile`.

Use this to restore a recorded installed state from a `Brewfile`.

`brew bundle upgrade` is shorthand for `brew bundle install --upgrade`.

You can specify the `Brewfile` location using `--file` or by setting the
`$HOMEBREW_BUNDLE_FILE` environment variable.

You can skip the installation of dependencies by adding space-separated values
to one or more of the following environment variables:
`$HOMEBREW_BUNDLE_BREW_SKIP`, `$HOMEBREW_BUNDLE_CASK_SKIP`,
`$HOMEBREW_BUNDLE_MAS_SKIP`, `$HOMEBREW_BUNDLE_TAP_SKIP`.

`-v`, `--verbose`

: Print output from commands as they are run.

`--no-upgrade`

: Do not run `brew upgrade` on outdated dependencies. Note they may still be
  upgraded by `brew install` if needed. Enabled by default if
  `$HOMEBREW_BUNDLE_NO_UPGRADE` is set.

`--upgrade`

: Run `brew upgrade` on outdated dependencies, even if
  `$HOMEBREW_BUNDLE_NO_UPGRADE` is set.

`--upgrade-formulae`

: Run `brew upgrade` on any of these comma-separated formulae, even if
  `$HOMEBREW_BUNDLE_NO_UPGRADE` is set.

`-f`, `--force`

: Run with `--force`/`--overwrite`.

`--force-cleanup`

: Perform cleanup after installing dependencies without asking.

`--zap`

: Use `zap` instead of `uninstall` when cleaning up casks after installing
  dependencies.

`brew bundle exec` \[`--check`\] \[`--no-secrets`\] \[`--sandbox=`*`path`*\] \[`--deny-network`\] *`command`*

: Run an external command in an isolated build environment based on the
  `Brewfile` dependencies.

This sanitised build environment ignores unrequested dependencies, which makes
sure that things you didn't specify in your `Brewfile` won't get picked up by
commands like `bundle install`, `npm install`, etc. It will also add compiler
flags which will help with finding keg-only dependencies like `openssl`,
`icu4c`, etc.

`--install`

: Run `install` before executing the command.

`--services`

: Temporarily start services while executing the command. Enabled by default if
  `$HOMEBREW_BUNDLE_SERVICES` is set.

`--check`

: Check that all dependencies in the Brewfile are installed before executing the
  command. Enabled by default if `$HOMEBREW_BUNDLE_CHECK` is set.

`--no-secrets`

: Attempt to remove secrets from the environment before executing the command.

`--sandbox`

: Run *`command`* in Homebrew's sandbox, allowing writes to *`path`* and
  Homebrew's temporary and cache directories.

`--deny-network`

: Deny network access from inside the sandbox.

`brew bundle env` \[`--check`\] \[`--no-secrets`\]

: Print the environment variables that would be set in a `brew bundle exec`
  environment.

`--install`

: Run `install` before printing the environment.

`--check`

: Check that all dependencies in the Brewfile are installed before printing the
  environment. Enabled by default if `$HOMEBREW_BUNDLE_CHECK` is set.

`--no-secrets`

: Attempt to remove secrets from the environment before printing it.

`brew bundle edit`

: Edit the `Brewfile` in your editor.

`--install`

: Run `install` before editing the `Brewfile`.

`brew bundle dump`

: Write all installed casks/formulae/images/taps into a `Brewfile` in the
  current directory or to a custom file specified with the `--file` option. This
  is useful as an installed-state snapshot and can be kept in version control
  and diffed.

`--install`

: Run `install` before dumping dependencies.

`-f`, `--force`

: Overwrite an existing `Brewfile`.

`--formula`

: Dump Homebrew formula dependencies.

`--no-formula`

: Dump without Homebrew formula dependencies. Enabled by default if
  `$HOMEBREW_BUNDLE_DUMP_NO_BREW` is set.

`--no-dump-brew`

: Dump without Homebrew formula dependencies. Enabled by default if
  `$HOMEBREW_BUNDLE_DUMP_NO_BREW` is set.

`--cask`

: Dump Homebrew cask dependencies.

`--no-cask`

: Dump without Homebrew cask dependencies. Enabled by default if
  `$HOMEBREW_BUNDLE_DUMP_NO_CASK` is set.

`--no-dump-cask`

: Dump without Homebrew cask dependencies. Enabled by default if
  `$HOMEBREW_BUNDLE_DUMP_NO_CASK` is set.

`--tap`

: Dump Homebrew tap dependencies.

`--no-tap`

: Dump without Homebrew tap dependencies. Enabled by default if
  `$HOMEBREW_BUNDLE_DUMP_NO_TAP` is set.

`--no-dump-tap`

: Dump without Homebrew tap dependencies. Enabled by default if
  `$HOMEBREW_BUNDLE_DUMP_NO_TAP` is set.

`--adoptable`

: Include casks for unmanaged macOS apps found by `brew adoptable-casks`.
  Enabled by default if `$HOMEBREW_BUNDLE_DUMP_ADOPTABLE` is set.

`--no-adoptable`

: Exclude casks listed by `brew adoptable-casks`.

`--mas`

: Dump Mac App Store dependencies.

`--vscode`

: Dump VSCode (and forks/variants) extensions.

`--go`

: Dump Go packages.

`--cargo`

: Dump Cargo packages.

`--uv`

: Dump uv tools.

`--flatpak`

: Dump Flatpak packages. Note: Linux only.

`--winget`

: Dump WinGet packages. Note: WSL only.

`--krew`

: Dump Krew plugins.

`--npm`

: Dump npm packages.

`--no-mas`

: `dump` without Mac App Store dependencies. Enabled by default if
  `$HOMEBREW_BUNDLE_DUMP_NO_MAS` is set.

`--no-dump-mas`

: `dump` without Mac App Store dependencies. Enabled by default if
  `$HOMEBREW_BUNDLE_DUMP_NO_MAS` is set.

`--no-vscode`

: `dump` without VSCode (and forks/variants) extensions. Enabled by default if
  `$HOMEBREW_BUNDLE_DUMP_NO_VSCODE` is set.

`--no-dump-vscode`

: `dump` without VSCode (and forks/variants) extensions. Enabled by default if
  `$HOMEBREW_BUNDLE_DUMP_NO_VSCODE` is set.

`--no-go`

: `dump` without Go packages. Enabled by default if
  `$HOMEBREW_BUNDLE_DUMP_NO_GO` is set.

`--no-dump-go`

: `dump` without Go packages. Enabled by default if
  `$HOMEBREW_BUNDLE_DUMP_NO_GO` is set.

`--no-cargo`

: `dump` without Cargo packages. Enabled by default if
  `$HOMEBREW_BUNDLE_DUMP_NO_CARGO` is set.

`--no-dump-cargo`

: `dump` without Cargo packages. Enabled by default if
  `$HOMEBREW_BUNDLE_DUMP_NO_CARGO` is set.

`--no-uv`

: `dump` without uv tools. Enabled by default if `$HOMEBREW_BUNDLE_DUMP_NO_UV`
  is set.

`--no-dump-uv`

: `dump` without uv tools. Enabled by default if `$HOMEBREW_BUNDLE_DUMP_NO_UV`
  is set.

`--no-flatpak`

: `dump` without Flatpak packages. Enabled by default if
  `$HOMEBREW_BUNDLE_DUMP_NO_FLATPAK` is set.

`--no-dump-flatpak`

: `dump` without Flatpak packages. Enabled by default if
  `$HOMEBREW_BUNDLE_DUMP_NO_FLATPAK` is set.

`--no-winget`

: `dump` without WinGet packages. Enabled by default if
  `$HOMEBREW_BUNDLE_DUMP_NO_WINGET` is set.

`--no-dump-winget`

: `dump` without WinGet packages. Enabled by default if
  `$HOMEBREW_BUNDLE_DUMP_NO_WINGET` is set.

`--no-krew`

: `dump` without Krew plugins. Enabled by default if
  `$HOMEBREW_BUNDLE_DUMP_NO_KREW` is set.

`--no-dump-krew`

: `dump` without Krew plugins. Enabled by default if
  `$HOMEBREW_BUNDLE_DUMP_NO_KREW` is set.

`--no-npm`

: `dump` without npm packages. Enabled by default if
  `$HOMEBREW_BUNDLE_DUMP_NO_NPM` is set.

`--no-dump-npm`

: `dump` without npm packages. Enabled by default if
  `$HOMEBREW_BUNDLE_DUMP_NO_NPM` is set.

`--no-describe`

: Do not add description comments above each line. Description comments are the
  default. Enabled by default if `$HOMEBREW_BUNDLE_NO_DESCRIBE` is set.

`--no-restart`

: Do not add `restart_service` to formula lines.

`brew bundle cleanup`

: Uninstall all dependencies not present in the `Brewfile`.

This workflow is useful for maintainers or testers who regularly install lots of
formulae.

When cleanup is performed, Homebrew's global trust store is reset to the trust
values declared by the `Brewfile`, removing trust entries not declared there.

Unless `--force` is passed, this prompts before removing anything and returns a
1 exit code if the prompt is declined or cannot be shown.

`--install`

: Run `install` before cleaning up dependencies.

`-f`, `--force`

: Actually perform cleanup operations and reset Homebrew's global trust store to
  the `Brewfile` values.

`--all`

: Clean up all supported dependencies.

`--formula`

: Clean up Homebrew formula dependencies.

`--no-formula`

: Clean up without Homebrew formula dependencies. Enabled by default if
  `$HOMEBREW_BUNDLE_CLEANUP_NO_BREW` is set.

`--no-cleanup-brew`

: Clean up without Homebrew formula dependencies. Enabled by default if
  `$HOMEBREW_BUNDLE_CLEANUP_NO_BREW` is set.

`--cask`

: Clean up Homebrew cask dependencies.

`--no-cask`

: Clean up without Homebrew cask dependencies. Enabled by default if
  `$HOMEBREW_BUNDLE_CLEANUP_NO_CASK` is set.

`--no-cleanup-cask`

: Clean up without Homebrew cask dependencies. Enabled by default if
  `$HOMEBREW_BUNDLE_CLEANUP_NO_CASK` is set.

`--tap`

: Clean up Homebrew tap dependencies.

`--no-tap`

: Clean up without Homebrew tap dependencies. Enabled by default if
  `$HOMEBREW_BUNDLE_CLEANUP_NO_TAP` is set.

`--no-cleanup-tap`

: Clean up without Homebrew tap dependencies. Enabled by default if
  `$HOMEBREW_BUNDLE_CLEANUP_NO_TAP` is set.

`--mas`

: Clean up Mac App Store dependencies.

`--no-mas`

: `cleanup` without Mac App Store dependencies. Enabled by default if
  `$HOMEBREW_BUNDLE_CLEANUP_NO_MAS` is set.

`--no-cleanup-mas`

: `cleanup` without Mac App Store dependencies. Enabled by default if
  `$HOMEBREW_BUNDLE_CLEANUP_NO_MAS` is set.

`--vscode`

: Clean up VSCode (and forks/variants) extensions.

`--no-vscode`

: `cleanup` without VSCode (and forks/variants) extensions. Enabled by default
  if `$HOMEBREW_BUNDLE_CLEANUP_NO_VSCODE` is set.

`--no-cleanup-vscode`

: `cleanup` without VSCode (and forks/variants) extensions. Enabled by default
  if `$HOMEBREW_BUNDLE_CLEANUP_NO_VSCODE` is set.

`--go`

: Clean up Go packages.

`--no-go`

: `cleanup` without Go packages. Enabled by default if
  `$HOMEBREW_BUNDLE_CLEANUP_NO_GO` is set.

`--no-cleanup-go`

: `cleanup` without Go packages. Enabled by default if
  `$HOMEBREW_BUNDLE_CLEANUP_NO_GO` is set.

`--cargo`

: Clean up Cargo packages.

`--no-cargo`

: `cleanup` without Cargo packages. Enabled by default if
  `$HOMEBREW_BUNDLE_CLEANUP_NO_CARGO` is set.

`--no-cleanup-cargo`

: `cleanup` without Cargo packages. Enabled by default if
  `$HOMEBREW_BUNDLE_CLEANUP_NO_CARGO` is set.

`--uv`

: Clean up uv tools.

`--no-uv`

: `cleanup` without uv tools. Enabled by default if
  `$HOMEBREW_BUNDLE_CLEANUP_NO_UV` is set.

`--no-cleanup-uv`

: `cleanup` without uv tools. Enabled by default if
  `$HOMEBREW_BUNDLE_CLEANUP_NO_UV` is set.

`--flatpak`

: Clean up Flatpak packages. Note: Linux only.

`--no-flatpak`

: `cleanup` without Flatpak packages. Enabled by default if
  `$HOMEBREW_BUNDLE_CLEANUP_NO_FLATPAK` is set.

`--no-cleanup-flatpak`

: `cleanup` without Flatpak packages. Enabled by default if
  `$HOMEBREW_BUNDLE_CLEANUP_NO_FLATPAK` is set.

`--winget`

: Clean up WinGet packages. Note: WSL only.

`--no-winget`

: `cleanup` without WinGet packages. Enabled by default if
  `$HOMEBREW_BUNDLE_CLEANUP_NO_WINGET` is set.

`--no-cleanup-winget`

: `cleanup` without WinGet packages. Enabled by default if
  `$HOMEBREW_BUNDLE_CLEANUP_NO_WINGET` is set.

`--krew`

: Clean up Krew plugins.

`--no-krew`

: `cleanup` without Krew plugins. Enabled by default if
  `$HOMEBREW_BUNDLE_CLEANUP_NO_KREW` is set.

`--no-cleanup-krew`

: `cleanup` without Krew plugins. Enabled by default if
  `$HOMEBREW_BUNDLE_CLEANUP_NO_KREW` is set.

`--npm`

: Clean up npm packages.

`--no-npm`

: `cleanup` without npm packages. Enabled by default if
  `$HOMEBREW_BUNDLE_CLEANUP_NO_NPM` is set.

`--no-cleanup-npm`

: `cleanup` without npm packages. Enabled by default if
  `$HOMEBREW_BUNDLE_CLEANUP_NO_NPM` is set.

`--zap`

: Clean up casks using the `zap` command instead of `uninstall`.

`brew bundle check`

: Check if all dependencies present in the `Brewfile` are installed.

This provides a successful exit code if everything is up-to-date, making it
useful for scripting. Use `--verbose` to list unmet dependencies.

`-v`, `--verbose`

: List all missing dependencies.

`--no-upgrade`

: Do not check for outdated dependencies. Note they may still be upgraded by
  `brew install` if needed. Enabled by default if `$HOMEBREW_BUNDLE_NO_UPGRADE`
  is set.

`--install`

: Run `install` before checking dependencies.

`brew bundle add` *`name`* \[...\]

: Add entries to your `Brewfile`. Adds formulae by default. Use `--cask`,
  `--tap`, `--vscode`, `--go`, `--cargo`, `--uv`, `--flatpak`, `--krew` and
  `--npm` to add the corresponding entry instead.

`--install`

: Run `install` before adding entries.

`--formula`

: Add Homebrew formula entries.

`--cask`

: Add Homebrew cask entries.

`--tap`

: Add Homebrew tap entries.

`--vscode`

: Add entries for VSCode (and forks/variants) extensions.

`--go`

: Add entries for Go packages.

`--cargo`

: Add entries for Cargo packages.

`--uv`

: Add entries for uv tools.

`--flatpak`

: Add entries for Flatpak packages. Note: Linux only.

`--krew`

: Add entries for Krew plugins.

`--npm`

: Add entries for npm packages.

`--no-describe`

: Do not add description comments above each line. Description comments are the
  default. Enabled by default if `$HOMEBREW_BUNDLE_NO_DESCRIBE` is set.

### `casks`

List all locally installable casks including short names.

### `cleanup` \[*`options`*\] \[*`formula`*\|*`cask`* ...\]

Remove stale lock files and outdated downloads for all formulae and casks, and
remove old versions of installed formulae. If arguments are specified, only do
this for the given formulae and casks. Removes all downloads more than 120 days
old. This can be adjusted with `$HOMEBREW_CLEANUP_MAX_AGE_DAYS`.

`--prune`

: Remove cache files older than *`days`*, such as downloads and formula and cask
  files from the API. Use `--prune=all` to remove them regardless of age.

`-n`, `--dry-run`

: Show what would be removed without removing anything.

`-s`, `--scrub`

: Remove cached downloads, including the latest versions. Keep downloads for
  installed formulae and casks. Use `--prune=all` to remove those too.

`--prune-prefix`

: Only prune the symlinks and directories from the prefix and remove no other
  files.

### `command` *`command`* \[...\]

Display the path to the file being used when invoking `brew` *`cmd`*.

### `command-not-found-init`

Print instructions for setting up the command-not-found hook for your shell. If
the output is not to a tty, print the appropriate handler script for your shell.

For more information, see: https://docs.brew.sh/Command-Not-Found

### `commands` \[`--quiet`\] \[`--include-aliases`\]

Show lists of built-in and external commands.

`-q`, `--quiet`

: List only the names of commands without category headers.

`--include-aliases`

: Include aliases of internal commands.

### `completions` \[*`subcommand`*\]

Control whether Homebrew automatically links external tap shell completion
files. Read more at <https://docs.brew.sh/Shell-Completion>.

`brew completions unlink`

: Unlink Homebrew's completions.

`brew completions` \[`state`\]

: Display the current state of Homebrew's completions.

`brew completions link`

: Link Homebrew's completions.

### `config`, `--config`

Show Homebrew and system configuration info useful for debugging. If you file a
bug report, you will be required to provide this information.

### `deps` \[*`options`*\] \[*`formula`*\|*`cask`* ...\]

Show dependencies for *`formula`*. When given multiple formula arguments, show
the intersection of dependencies for each formula. By default, `deps` shows all
required and recommended dependencies.

If any version of each formula argument is installed and no other options are
passed, this command displays their actual runtime dependencies (similar to
`brew linkage`), which may differ from a formula's declared dependencies.

*Note:* `--missing` and `--skip-recommended` have precedence over `--include-*`.

`-n`, `--topological`

: Sort dependencies in topological order.

`-1`, `--direct`

: Show only the direct dependencies declared in the formula.

`--union`

: Show the union of dependencies for multiple *`formula`*, instead of the
  intersection.

`--full-name`

: List dependencies by their full name.

`--include-implicit`

: Include implicit dependencies used to download and unpack source files.

`--include-build`

: Include `:build` dependencies for *`formula`*.

`--include-optional`

: Include `:optional` dependencies for *`formula`*.

`--include-test`

: Include `:test` dependencies for *`formula`* (non-recursive unless `--graph`
  or `--tree`).

`--skip-recommended`

: Skip `:recommended` dependencies for *`formula`*.

`--include-requirements`

: Include requirements in addition to dependencies for *`formula`*.

`--tree`

: Show dependencies as a tree. When given multiple formula arguments, show
  individual trees for each formula.

`--prune`

: Prune parts of tree already seen.

`--graph`

: Show dependencies as a directed graph.

`--dot`

: Show text-based graph description in DOT format.

`--annotate`

: Mark any build, test, implicit, optional, or recommended dependencies as such
  in the output.

`--installed`

: List dependencies for formulae that are currently installed. If *`formula`* is
  specified, list only its dependencies that are currently installed.

`--brewfile`

: Use formulae and casks listed in a Brewfile as inputs. Defaults to
  `./Brewfile`; use `--brewfile=`*`path`* to specify another.

`--missing`

: Show only missing dependencies.

`--for-each`

: Switch into the mode used when evaluating all formulae and casks, but only
  list dependencies for each provided *`formula`*, one formula per line.

`--HEAD`

: Show dependencies for HEAD version instead of stable version.

`--os`

: Show dependencies for the given operating system.

`--arch`

: Show dependencies for the given CPU architecture.

`--formula`

: Treat all named arguments as formulae.

`--cask`

: Treat all named arguments as casks.

### `desc` \[*`options`*\] *`formula`*\|*`cask`*\|*`text`*\|`/`*`regex`*`/` \[...\]

Display *`formula`*'s name and one-line description. The cache is created on the
first search, making that search slower than subsequent ones.

`-s`, `--search`

: Search both names and descriptions for *`text`*. If *`text`* is flanked by
  slashes, it is interpreted as a regular expression.

`-n`, `--name`

: Search just names for *`text`*. If *`text`* is flanked by slashes, it is
  interpreted as a regular expression.

`-d`, `--description`

: Search just descriptions for *`text`*. If *`text`* is flanked by slashes, it
  is interpreted as a regular expression.

`--formula`

: Treat all named arguments as formulae.

`--cask`

: Treat all named arguments as casks.

### `developer` \[*`subcommand`*\]

Control Homebrew's developer mode. When developer mode is enabled, `brew update`
will update Homebrew to the latest commit on the `main` branch instead of the
latest stable version along with some other behaviour changes.

`brew developer` \[`state`\]

: Display the current state of Homebrew's developer mode.

`brew developer on`

: Turn Homebrew's developer mode on.

`brew developer off`

: Turn Homebrew's developer mode off.

### `docs`

Open Homebrew's online documentation at <https://docs.brew.sh> in a browser.

### `doctor`, `dr` \[`--list-checks`\] \[`--audit-debug`\] \[*`diagnostic_check`* ...\]

Check your system for potential problems. Exit with a non-zero status if any
checks report problems.

These warnings help Homebrew's maintainers debug issues. If everything is
working, ignore them and please do not file an issue.

`--list-checks`

: List available checks. Pass their names to `brew doctor` to run them
  individually.

`-D`, `--audit-debug`

: Enable debugging and profiling of checks.

### `exec`, `x` \[`--formulae=`*`formulae`*\] \[`--sandbox=`*`path`*\] \[`--deny-network`\] \[`--`\] *`command`* \[*`args`* ...\]

Run *`command`* in an environment populated by Homebrew formulae.

If `--formulae` is passed, Homebrew installs those comma-separated formulae if
needed, prepends their executable directories and those of their dependencies to
`PATH` and runs *`command`*. This allows *`command`* to be a script path such as
`./script.sh`.

If `--formulae` is omitted, Homebrew finds a formula that provides *`command`*,
installs it if needed and runs that executable.

Example: `brew exec --formulae=jq,yq -- ./script.sh`

Scripts can also use a shebang on systems with `env -S`: `#!/usr/bin/env -S brew
exec --formulae=jq,yq -- bash`

`--formulae`

: Comma-separated formulae to install and add to `PATH` before running
  *`command`*.

`--sandbox`

: Run *`command`* in Homebrew's sandbox, allowing writes to *`path`* and
  Homebrew's temporary and cache directories.

`--deny-network`

: Deny network access from inside the sandbox.

### `fetch` \[*`options`*\] *`formula`*\|*`cask`* \[...\]

Download a bottle (if available) or source packages for *`formula`*e and
binaries for *`cask`*s. For files, also print SHA-256 checksums.

`--os`

: Download for `macos`, `linux`, a macOS release name (e.g. `tahoe`) or `all`
  operating systems.

`--arch`

: Download for the given CPU architecture. Use `arm` for ARM64, `intel` for
  x86-64 or `all` for both.

`--all-platforms`

: Download for every supported operating system and architecture, plus each
  language for *`cask`*s, fetching each distinct URL once.

`--bottle-tag`

: Download a bottle for the given tag (e.g. `arm64_tahoe`).

`--HEAD`

: Fetch HEAD version instead of stable version.

`-f`, `--force`

: Remove a previously cached version and re-fetch.

`-v`, `--verbose`

: Print download locations and show VCS checkout details.

`--retry`

: Retry if downloading fails or re-download if the checksum of a previously
  cached version no longer matches. Tries at most 5 times with exponential
  backoff.

`--deps`

: Also download dependencies for any listed *`formula`*.

`--test`

: Also download test resources and their patches for each *`formula`*.

`-s`, `--build-from-source`

: Download source packages rather than a bottle.

`--build-bottle`

: Download source packages (for eventual bottling) rather than a bottle.

`--force-bottle`

: Download a bottle if it exists for the current or newest version of macOS,
  even if it would not be used during installation.

`--formula`

: Treat all named arguments as formulae.

`--cask`

: Treat all named arguments as casks.

### `formulae`

List all locally installable formulae including short names.

### `gist-logs` \[`--new-issue`\] \[`--private`\] *`formula`*

Upload logs for a failed build of *`formula`* to a new Gist. Presents an error
message if no logs are found.

`-n`, `--new-issue`

: Automatically create a new issue in the appropriate GitHub repository after
  creating the Gist.

`-p`, `--private`

: The Gist will be marked private and will not appear in listings but will be
  accessible with its link.

### `help` \[*`command`* ...\]

Outputs the usage instructions for `brew` *`command`*. Equivalent to `brew
--help` *`command`*.

### `home`, `homepage` \[`--formula`\] \[`--cask`\] \[*`formula`*\|*`cask`* ...\]

Open a *`formula`* or *`cask`*'s homepage in a browser, or open Homebrew's own
homepage if no argument is provided.

`--formula`

: Treat all named arguments as formulae.

`--cask`

: Treat all named arguments as casks.

### `info`, `abv` \[*`options`*\] \[*`formula`*\|*`cask`* ...\]

Show installation statistics or details about the named formulae and casks.

`--analytics`

: List global Homebrew analytics data or, if specified, installation and build
  error data for *`formula`* (provided neither `$HOMEBREW_NO_ANALYTICS` nor
  `$HOMEBREW_NO_GITHUB_API` are set).

`--days`

: How many days of analytics data to retrieve. The value for *`days`* must be
  `30`, `90` or `365`. The default is `30`.

`--category`

: Which type of analytics data to retrieve. The value for *`category`* must be
  `install`, `install-on-request` or `build-error`; `cask-install` or
  `os-version` may be specified if *`formula`* is not. The default is `install`.

`--github`

: Open the GitHub source page for *`formula`* and *`cask`* in a browser. To view
  the history locally: `brew log -p` *`formula`* or *`cask`*

`--json`

: Print a JSON representation. Currently the default value for *`version`* is
  `v1`.`v1` is valid for *`formula`* only. `v2` is valid for both *`formula`*
  and *`cask`*.See the docs for examples of using the JSON output:
  <https://docs.brew.sh/Querying-Brew>

`--installed`

: Output a human-readable inventory of installed formulae and casks. If `--json`
  is passed, print JSON for installed formulae and, with `--json=v2`, installed
  casks.

`--variations`

: Include the variations hash in each formula's JSON output.

`-v`, `--verbose`

: Show more verbose data for *`formula`*, or full information with
  `--installed`.

`--formula`

: Treat all named arguments as formulae.

`--cask`

: Treat all named arguments as casks.

`--sizes`

: Show the size of installed formulae and casks.

### `install` \[*`options`*\] *`formula`*\|*`cask`* \[...\]

Install a *`formula`* or *`cask`*. Additional options specific to a *`formula`*
may be appended to the command.

Homebrew upgrades a named *`formula`* if it is already installed and outdated.
Set `HOMEBREW_NO_INSTALL_UPGRADE=1` to skip this upgrade.

Homebrew upgrades outdated dependants and reinstalls those with broken library
links. Set `HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK=1` to skip this check.

Homebrew runs `brew cleanup` for the installed packages and, every
`$HOMEBREW_CLEANUP_PERIODIC_FULL_DAYS` days, for all packages. Set
`HOMEBREW_NO_INSTALL_CLEANUP=1` to skip automatic cleanup.

In a terminal, Homebrew asks for confirmation if the plan includes dependencies
or dependants. It skips the prompt in non-interactive sessions.

`-d`, `--debug`

: If brewing fails, open an interactive debugging session with access to IRB or
  a shell inside the temporary build directory.

`--display-times`

: Print install times for each package at the end of the run. Enabled by default
  if `$HOMEBREW_DISPLAY_INSTALL_TIMES` is set.

`-f`, `--force`

: Install formulae without checking for previously installed keg-only or
  non-migrated versions. When installing casks, overwrite existing files
  (binaries and symlinks are excluded, unless originally from the same cask).

`-v`, `--verbose`

: Print the verification and post-install steps.

`-n`, `--dry-run`

: Show what would be installed without installing anything.

`--as-dependency`

: Install *`formula`* or *`cask`* as a dependency without marking it as
  installed on request. Previously requested packages retain their status.

`-y`, `--no-ask`

: Skip the confirmation prompt. Enabled by default if `$HOMEBREW_NO_ASK` is set.

`--formula`

: Treat all named arguments as formulae.

`--ignore-dependencies`

: An unsupported Homebrew development option to skip installing any dependencies
  of any kind. If the dependencies are not already present, the formula will
  have issues. If you're not developing Homebrew, consider adjusting your PATH
  rather than using this option.

`--only-dependencies`

: Install the dependencies with specified options but do not install the formula
  itself.

`--cc`

: Attempt to compile using the specified *`compiler`*, which should be the name
  of the compiler's executable, e.g. `gcc-9` for GCC 9. In order to use LLVM's
  clang, specify `llvm_clang`. To use the Apple-provided clang, specify `clang`.
  This option will only accept compilers that are provided by Homebrew or
  bundled with macOS. Please do not file issues if you encounter errors while
  using this option.

`-s`, `--build-from-source`

: Compile *`formula`* from source even if a bottle is provided. Dependencies
  will still be installed from bottles if they are available.

`--force-bottle`

: Install from a bottle if it exists for the current or newest version of macOS,
  even if it would not normally be used for installation.

`--include-test`

: Install testing dependencies required to run `brew test` *`formula`*.

`--HEAD`

: If *`formula`* defines it, install the HEAD version, aka. main, trunk,
  unstable, master.

`--fetch-HEAD`

: Fetch the upstream repository to detect if the HEAD installation of the
  formula is outdated. Otherwise, the repository's HEAD will only be checked for
  updates when a new stable or development version has been released.

`--keep-tmp`

: Retain the temporary files created during installation.

`--debug-symbols`

: Generate debug symbols on build. Source will be retained in a cache directory.

`--build-bottle`

: Prepare the formula for eventual bottling during installation, skipping any
  post-install steps.

`--skip-post-install`

: Install but skip any post-install steps.

`--skip-link`

: Install but skip linking the keg into the prefix.

`--bottle-arch`

: Optimise bottles for the specified architecture rather than the oldest
  architecture supported by the version of macOS the bottles are built on.

`-i`, `--interactive`

: Download and patch *`formula`*, then open a shell. This allows the user to run
  `./configure --help` and otherwise determine how to turn the software package
  into a Homebrew package. If *`formula`* has a `fetch` block, first open a
  shell with network access after it runs.

`-g`, `--git`

: Create a Git repository, useful for creating patches to the software.

`--overwrite`

: Delete files that already exist in the prefix while linking.

`--cask`

: Treat all named arguments as casks.

`--[no-]binaries`

: Disable/enable linking of helper executables (default: enabled).

`--require-sha`

: Require all casks to have a checksum.

`--adopt`

: Adopt existing artifacts in the destination that are identical to those being
  installed. Cannot be combined with `--force`.

`--skip-cask-deps`

: Skip installing cask dependencies.

`--zap`

: For use with `brew reinstall --cask`. Remove all files associated with a cask.
  *May remove files which are shared between applications.*

### `leaves` \[`--installed-on-request`\] \[`--installed-as-dependency`\]

List installed formulae that are not dependencies of another installed formula
or cask.

`-r`, `--installed-on-request`

: Only list leaves that were manually installed.

`-p`, `--installed-as-dependency`

: Only list leaves that were installed as dependencies.

### `link`, `ln` \[*`options`*\] *`installed_formula`*\|*`installed_cask`* \[...\]

Symlink all of *`formula`*'s installed files or *`cask`*'s binaries, manpages
and shell completions into Homebrew's prefix. This is done automatically when
you install formulae and casks but can be useful for manual installations.

`--overwrite`

: Delete files that already exist in the prefix while linking.

`-n`, `--dry-run`

: List files which would be linked or deleted by `brew link --overwrite` without
  actually linking or deleting any files.

`-f`, `--force`

: Link keg-only formulae, except those that could override macOS software in the
  default prefix. For casks, overwrite existing symlinks from the same cask.

`--HEAD`

: Link the HEAD version of the formula if it is installed.

`--formula`

: Treat all named arguments as formulae.

`--cask`

: Treat all named arguments as casks.

### `list`, `ls` \[*`options`*\] \[*`installed_formula`*\|*`installed_cask`* ...\]

List all installed formulae and casks. If *`formula`* is provided, summarise the
paths within its current keg. If *`cask`* is provided, list its artifacts.

`--formula`

: List only formulae, or treat all named arguments as formulae.

`--cask`

: List only casks, or treat all named arguments as casks.

`--full-name`

: Print formulae with fully-qualified names. Unless `--full-name`, `--versions`
  or `--pinned` are passed, other options (i.e. `-1`, `-l`, `-r` and `-t`) are
  passed to `ls`(1) which produces the actual output.

`--versions`

: Show installed versions. Supply formula names, or cask names with `--cask`, to
  limit the list.

`--json`

: Output installed formulae and casks with versions, linked and opt-linked
  formula versions and pinned versions as JSON using the fast Bash command path.
  Requires `--versions`, no named arguments and `jq`.

`--multiple`

: Only show formulae with multiple versions installed. Implies `--versions`.

`--pinned`

: List only pinned packages, or only the specified (pinned) packages if
  *`formula`* or *`cask`* are provided. See also `pin`, `unpin`.

`--installed-on-request`

: List the formulae installed on request.

`--no-installed-on-request`

: List the formulae not installed on request (i.e. installed as dependencies).

`--poured-from-bottle`

: List the formulae installed from a bottle.

`--built-from-source`

: List the formulae compiled from source.

`-1`

: Force output to be one entry per line. This is the default when output is not
  to a terminal.

`-l`

: List formulae and/or casks in long format. Has no effect when a formula or
  cask name is passed as an argument.

`-r`

: Reverse the order of formula and/or cask sorting to list the oldest entries
  first. Has no effect when a formula or cask name is passed as an argument.

`-t`

: Sort formulae and/or casks by time modified, listing most recently modified
  first. Has no effect when a formula or cask name is passed as an argument.

### `log` \[*`options`*\] \[*`formula`*\|*`cask`*\]

Show the `git log` for *`formula`* or *`cask`*, or show the log for the Homebrew
repository if no formula or cask is provided.

`-p`, `--patch`

: Also print patch from commit.

`--stat`

: Also print diffstat from commit.

`--oneline`

: Print only one line per commit.

`-1`

: Print only one commit.

`-n`, `--max-count`

: Print only a specified number of commits.

`--formula`

: Treat all named arguments as formulae.

`--cask`

: Treat all named arguments as casks.

### `mcp-server` \[`--debug`\]

Starts the Homebrew MCP (Model Context Protocol) server.

`-d`, `--debug`

: Enable debug logging to stderr.

### `migrate` \[*`options`*\] *`installed_formula`*\|*`installed_cask`* \[...\]

Migrate renamed packages to new names, where *`formula`* are old names of
packages.

`-f`, `--force`

: Treat installed *`formula`* and provided *`formula`* as if they are from the
  same taps and migrate them anyway.

`-n`, `--dry-run`

: Show what would be migrated without migrating anything.

`--formula`

: Only migrate formulae.

`--cask`

: Only migrate casks.

### `missing` \[`--hide=`\] \[*`formula`*\|*`cask`* ...\]

Check the given *`formula`* kegs and *`cask`* installations for missing
dependencies. With no arguments, check all installed formulae and casks. Exit
with a non-zero status if any dependencies are missing. Print installation
instructions to standard error unless `--hide` is used.

`--hide`

: Act as if none of the specified *`hidden`* are installed. *`hidden`* should be
  a comma-separated list of formulae or casks.

### `nodenv-sync`

Create symlinks for Homebrew's installed NodeJS versions in
`~/.nodenv/versions`.

Note that older version symlinks will also be created so e.g. NodeJS 19.1.0 will
also be symlinked to 19.0.0.

### `options` \[`--compact`\] \[`--installed`\] \[*`formula`* ...\]

Show install options specific to *`formula`*.

`--compact`

: Show all options on a single line separated by spaces.

`--installed`

: Show options for formulae that are currently installed.

### `outdated` \[*`options`*\] \[*`formula`*\|*`cask`* ...\]

List installed casks and formulae that have an updated version available. By
default, version information is displayed in interactive shells and suppressed
otherwise.

`-q`, `--quiet`

: List only the names of outdated kegs (takes precedence over `--verbose`).

`-v`, `--verbose`

: Include detailed version information.

`--formula`

: List only outdated formulae.

`--cask`

: List only outdated casks.

`--json`

: Print outdated formulae and casks in JSON format. The default and only
  supported version is `v2`.

`--minimum-version`

: Only list a named formula or cask with an installed version below the given
  minimum version.

`--vulnerable`

: Only list outdated formulae with open vulnerabilities from OSV.dev. Stop if
  any candidate cannot be reliably scanned. Implies `--formula`.

`--severity`

: Only select findings at or above `low`, `medium`, `high` or `critical`.

`--fetch-HEAD`

: Fetch the upstream repository to detect if the HEAD installation of the
  formula is outdated. Otherwise, the repository's HEAD will only be checked for
  updates when a new stable or development version has been released.

`-g`, `--greedy`

: Also include outdated casks with `version :latest` and `auto_updates true`
  casks that would otherwise be skipped. Enabled by default if
  `$HOMEBREW_UPGRADE_GREEDY` is set.

`--greedy-latest`

: Also include outdated casks including those with `version :latest`.

`--greedy-auto-updates`

: Also include outdated `auto_updates true` casks that would otherwise be
  skipped.

### `pin` \[`--formula`\] \[`--cask`\] *`installed_formula`*\|*`installed_cask`* \[...\]

Pin the specified package, preventing it from being upgraded when issuing the
`brew upgrade` *`formula`* or *`cask`* command. See also `unpin`.

*Note:* Other packages which depend on newer versions of a pinned formula might
not install or run correctly. Pinned casks with `auto_updates true` may update
themselves outside Homebrew.

`--formula`

: Treat all named arguments as formulae.

`--cask`

: Treat all named arguments as casks.

### `postinstall`, `post_install` *`installed_formula`* \[...\]

Rerun the post-install steps for *`formula`*.

### `pyenv-sync`

Create symlinks for Homebrew's installed Python versions in `~/.pyenv/versions`.

Note that older patch version symlinks will be created and linked to the minor
version so e.g. Python 3.11.0 will also be symlinked to 3.11.3.

### `rbenv-sync`

Create symlinks for Homebrew's installed Ruby versions in `~/.rbenv/versions`.

Note that older version symlinks will also be created so e.g. Ruby 3.2.1 will
also be symlinked to 3.2.0.

### `readall` \[*`options`*\] \[*`tap`* ...\]

Import all items from the specified *`tap`*, or from all installed taps if none
is provided. This can be useful for debugging issues across all items when
making significant changes to `formula.rb`, testing the performance of loading
all items or checking if any current formulae/casks have Ruby issues.

`--os`

: Read using the given operating system. (Pass `all` to simulate all operating
  systems.)

`--arch`

: Read using the given CPU architecture. (Pass `all` to simulate all
  architectures.)

`--aliases`

: Verify any alias symlinks in each tap.

`--syntax`

: Syntax-check all of Homebrew's Ruby files (if no *`tap`* is passed).

`--no-simulate`

: Don't simulate other system configurations when checking formulae and casks.

### `reinstall` \[*`options`*\] *`formula`*\|*`cask`* \[...\]

Uninstall and then reinstall a *`formula`* or *`cask`* using the same options it
was originally installed with, plus any appended options specific to a
*`formula`*.

Homebrew upgrades outdated dependants and reinstalls those with broken library
links. Set `HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK=1` to skip this check.

Homebrew runs `brew cleanup` for the reinstalled packages and, every
`$HOMEBREW_CLEANUP_PERIODIC_FULL_DAYS` days, for all packages. Set
`HOMEBREW_NO_INSTALL_CLEANUP=1` to skip automatic cleanup.

In a terminal, Homebrew asks for confirmation if the plan includes dependencies
or dependants. It skips the prompt in non-interactive sessions.

`-d`, `--debug`

: If brewing fails, open an interactive debugging session with access to IRB or
  a shell inside the temporary build directory.

`--display-times`

: Print install times for each package at the end of the run. Enabled by default
  if `$HOMEBREW_DISPLAY_INSTALL_TIMES` is set.

`-f`, `--force`

: Install without checking for previously installed keg-only or non-migrated
  versions.

`-v`, `--verbose`

: Print the verification and post-install steps.

`-y`, `--no-ask`

: Skip the confirmation prompt. Enabled by default if `$HOMEBREW_NO_ASK` is set.

`--formula`

: Treat all named arguments as formulae.

`-s`, `--build-from-source`

: Compile *`formula`* from source even if a bottle is available.

`-i`, `--interactive`

: Download and patch *`formula`*, then open a shell. This allows the user to run
  `./configure --help` and otherwise determine how to turn the software package
  into a Homebrew package. If *`formula`* has a `fetch` block, first open a
  shell with network access after it runs.

`--force-bottle`

: Install from a bottle if it exists for the current or newest version of macOS,
  even if it would not normally be used for installation.

`--keep-tmp`

: Retain the temporary files created during installation.

`--debug-symbols`

: Generate debug symbols on build. Source will be retained in a cache directory.

`-g`, `--git`

: Create a Git repository, useful for creating patches to the software.

`--cask`

: Treat all named arguments as casks.

`--[no-]binaries`

: Disable/enable linking of helper executables (default: enabled).

`--require-sha`

: Require all casks to have a checksum.

`--adopt`

: Adopt existing artifacts in the destination that are identical to those being
  installed. Cannot be combined with `--force`.

`--skip-cask-deps`

: Skip installing cask dependencies.

`--zap`

: For use with `brew reinstall --cask`. Remove all files associated with a cask.
  *May remove files which are shared between applications.*

### `sandbox-exec` \[`--deny-network`\] *`writable-path`* \[`--`\] *`command`* \[*`args`* ...\]

Run *`command`* in Homebrew's sandbox, allowing writes to *`writable-path`* and
Homebrew's temporary and cache directories.

Example: `brew sandbox-exec . -- make test`

`--deny-network`

: Deny network access from inside the sandbox.

### `search`, `-S` \[*`options`*\] *`text`*\|`/`*`regex`*`/` \[...\]

Perform a substring search of cask tokens and formula names for *`text`*. If
*`text`* is flanked by slashes, it is interpreted as a regular expression.

`--formula`

: Search for formulae.

`--cask`

: Search for casks.

`--desc`

: Search for formulae with a description matching *`text`* and casks with a name
  or description matching *`text`*.

`--pull-request`

: Search for GitHub pull requests containing *`text`*.

`--open`

: Search for only open GitHub pull requests.

`--closed`

: Search for only closed GitHub pull requests.

`--alpine`

: Search for *`text`* in the given database.

`--repology`

: Search for *`text`* in the given database.

`--macports`

: Search for *`text`* in the given database.

`--fink`

: Search for *`text`* in the given database.

`--opensuse`

: Search for *`text`* in the given database.

`--fedora`

: Search for *`text`* in the given database.

`--archlinux`

: Search for *`text`* in the given database.

`--debian`

: Search for *`text`* in the given database.

`--ubuntu`

: Search for *`text`* in the given database.

### `services` \[*`subcommand`*\]

Manage background services with macOS' `launchctl`(1) daemon manager or Linux's
`systemctl`(1) service manager.

If `sudo` is passed, operate on `/Library/LaunchDaemons` or
`/usr/lib/systemd/system` (started at boot). Otherwise, operate on
`~/Library/LaunchAgents` or `~/.config/systemd/user` (started at login).

Services started with `sudo` will run as root unless configured otherwise.
Running `brew` with `sudo` also trusts the Homebrew prefix owner to run
arbitrary code as root: they can modify `brew` itself and the code it loads.
Only use `sudo` if you trust the prefix owner and the service software.

Environment variables can be added or overridden for a service by creating
`$HOMEBREW_USER_CONFIG_HOME/services/<formula>.env` (defaults to
`~/.homebrew/services/<formula>.env`). The file uses `KEY=value` format, one per
line; lines starting with `#` are comments. Changes take effect on the next
`brew services restart` and persist across upgrades.

`--sudo-service-user`

: When run as root on macOS, run the service(s) as this user.

\[`sudo`\] `brew services stop` \[`--keep`\] \[`--no-wait`\|`--max-wait=`\] (*`formula`*\|`--all`)

: Stop the service *`formula`* immediately and unregister it from launching at
  login (or boot), unless `--keep` is specified.

`--max-wait`

: Wait at most this many seconds for `stop` to finish stopping a service.
  Defaults to 60. Set this to zero (0) seconds to wait indefinitely.

`--no-wait`

: Don't wait for `stop` to finish stopping the service.

`--keep`

: When stopped, don't unregister the service from launching at login (or boot).

`--all`

: Stop all services and unregister them from launching at login (or boot),
  unless `--keep` is specified.

\[`sudo`\] `brew services start` (*`formula`*\|`--all`) \[`--file=`*`path`*\]

: Start the service *`formula`* immediately and register it to launch at login
  (or boot).

`--file`

: Use the service file from this location to `start` the service.

`--all`

: Start all services and register them to launch at login (or boot).

`brew services run` (*`formula`*\|`--all`) \[`--file=`*`path`*\]

: Run *`formula`* as your own user without registering it at login.

`--file`

: Use the service file from this location to `run` the service.

`--all`

: Run all services as your own user without registering them at login.

\[`sudo`\] `brew services restart` (*`formula`*\|`--all`) \[`--file=`*`path`*\]

: Stop (if necessary) and start the service *`formula`* immediately and register
  it to launch at login (or boot).

`--file`

: Use the service file from this location to `start` the service.

`--all`

: Restart all services.

\[`sudo`\] `brew services` \[`list`\] \[`--json`\] \[`--debug`\]

: List information about all managed services for the current user (or root).
  Provides more output from Homebrew and `launchctl`(1) or `systemctl`(1) if run
  with `--debug`.

`--json`

: Output as JSON.

\[`sudo`\] `brew services kill` (*`formula`*\|`--all`)

: Stop the service *`formula`* immediately but keep it registered to launch at
  login (or boot).

`--all`

: Stop all services immediately but keep them registered to launch at login (or
  boot).

\[`sudo`\] `brew services info` (*`formula`*\|`--all`) \[`--json`\]

: Show details for the selected services.

`--all`

: List all managed services.

`--json`

: Output as JSON.

\[`sudo`\] `brew services cleanup`

: Remove all unused services.

### `setup-ruby` \[*`command`* ...\]

Installs and configures Homebrew's Ruby. If `command` is passed, it will only
run Bundler if necessary for that command.

### `shellenv` \[*`shell`* ...\]

Valid shells: bash\|csh\|fish\|pwsh\|sh\|tcsh\|zsh

Print export statements. When run in a shell, this installation of Homebrew will
be added to your `$PATH`, `$MANPATH`, and `$INFOPATH`.

The variables `$HOMEBREW_PREFIX`, `$HOMEBREW_CELLAR` and `$HOMEBREW_REPOSITORY`
are also exported to avoid querying them multiple times. To help guarantee
idempotence, this command produces no output when Homebrew's `bin` and `sbin`
directories are first and second respectively in your `$PATH`. Consider adding
evaluation of this command's output to your dotfiles (e.g. `~/.bash_profile` or
`~/.zprofile` on macOS and `~/.bashrc` or `~/.zshrc` on Linux) with e.g.: `eval
"$(brew shellenv zsh)"` or `eval "$(brew shellenv bash)"`

The shell should be specified explicitly with a supported shell name parameter
but will be detected automatically if not provided (but this may not be
correct). Unknown shells will output POSIX exports.

### `source` \[*`formula`* ...\]

Open a *`formula`*'s source repository in a browser, or open Homebrew's own
repository if no argument is provided.

The repository URL is determined from the formula's head URL, stable URL, or
homepage. Supports GitHub, GitLab, Bitbucket, Codeberg and SourceHut
repositories.

### `tab` \[*`options`*\] *`installed_formula`*\|*`installed_cask`* \[...\]

Edit tab information for installed formulae or casks.

This can be useful when you want to control whether an installed formula should
be removed by `brew autoremove`. To prevent removal, mark the formula as
installed on request; to allow removal, mark the formula as not installed on
request.

`--installed-on-request`

: Mark *`installed_formula`* or *`installed_cask`* as installed on request.

`--no-installed-on-request`

: Mark *`installed_formula`* or *`installed_cask`* as not installed on request.

`--formula`

: Only mark formulae.

`--cask`

: Only mark casks.

### `tap` \[*`options`*\] \[*`user`*`/`*`repo`*\] \[*`URL`*\]

Tap a repository containing formulae, casks, or external commands. If no
arguments are provided, list all installed taps.

With *`URL`* unspecified, tap a repository from GitHub using HTTPS. Since so
many taps are hosted on GitHub, this command is a shortcut for:

`brew tap` *`user`*`/`*`repo`* `https://github.com/`*`user`*`/homebrew-`*`repo`*

With *`URL`* specified, tap a repository from anywhere, using any transport
protocol that `git`(1) handles. Unlike the one-argument form of `tap` which
simplifies things, the two-argument form makes no assumptions, so taps can be
cloned from places other than GitHub and using protocols other than HTTPS, e.g.
SSH, git, HTTP, FTP(S), rsync.

`--custom-remote`

: Install or change a tap with a custom remote. Useful for mirrors.

`--repair`

: Add missing symlinks to tap manpages and shell completions. Correct git remote
  refs for any taps where upstream HEAD branch has been renamed.

`-f`, `--force`

: Force install core taps even under API mode.

### `tap-info` \[`--installed`\] \[`--json`\] \[*`tap`* ...\]

Show detailed information about one or more *`tap`*s. If no *`tap`* names are
provided, display brief statistics for all installed taps.

`--installed`

: Show information on each installed tap.

`--json`

: Print a JSON representation of *`tap`*. Currently the default and only
  accepted value for *`version`* is `v1`. See the docs for examples of using the
  JSON output: <https://docs.brew.sh/Querying-Brew>

### `trust` \[*`options`*\] \[*`target`* ...\]

Trust non-official tap formulae, casks or commands so Homebrew may load them.
Trusted entries are stored in `${XDG_CONFIG_HOME}/homebrew/trust.json` if
`$XDG_CONFIG_HOME` is set or `~/.homebrew/trust.json` otherwise.

`--tap`

: Trust the named tap.

`--formula`

: Trust the named formula.

`--cask`

: Trust the named cask.

`--command`

: Trust the named external command.

`--json`

: Print trusted entries as JSON. A *`version`* number is required. The only
  accepted value for *`version`* is `v1`.

### `unalias` *`alias`* \[...\]

Remove aliases.

### `uninstall`, `remove`, `rm` \[*`options`*\] *`installed_formula`*\|*`installed_cask`* \[...\]

Uninstall a *`formula`* or *`cask`*.

`-f`, `--force`

: Delete all installed versions of *`formula`*. Uninstall even if *`cask`* is
  not installed, overwrite existing files and ignore errors when removing files.

`-n`, `--dry-run`

: Show what would be uninstalled and autoremoved without removing anything.

`--zap`

: Remove all files associated with a *`cask`*. *May remove files which are
  shared between applications.*

`--ignore-dependencies`

: Don't fail uninstall, even if *`formula`* is a dependency of any installed
  formulae.

`--formula`

: Treat all named arguments as formulae.

`--cask`

: Treat all named arguments as casks.

### `unlink` \[*`options`*\] *`installed_formula`*\|*`installed_cask`* \[...\]

Remove symlinks for *`formula`* or *`cask`* from Homebrew's prefix. This can be
useful for temporarily disabling a formula: `brew unlink` *`formula`* `&&`
*`commands`* `&& brew link` *`formula`*

`-n`, `--dry-run`

: List files which would be unlinked without actually unlinking or deleting any
  files.

`--formula`

: Treat all named arguments as formulae.

`--cask`

: Treat all named arguments as casks.

### `unpin` \[`--formula`\] \[`--cask`\] *`installed_formula`*\|*`installed_cask`* \[...\]

Unpin the specified package, allowing it to be upgraded by `brew upgrade`
*`formula`* or *`cask`*. See also `pin`.

`--formula`

: Treat all named arguments as formulae.

`--cask`

: Treat all named arguments as casks.

### `untap` \[`--force`\] *`tap`* \[...\]

Remove a tapped formula repository.

`-f`, `--force`

: Uninstall all formulae and casks from this tap with `--force` before
  untapping.

### `untrust` \[*`options`*\] \[*`target`* ...\]

Stop trusting non-official tap formulae, casks or commands. Trusted entries are
stored in `${XDG_CONFIG_HOME}/homebrew/trust.json` if `$XDG_CONFIG_HOME` is set
or `~/.homebrew/trust.json` otherwise.

`--tap`

: Untrust the named tap.

`--formula`

: Untrust the named formula.

`--cask`

: Untrust the named cask.

`--command`

: Untrust the named external command.

### `update`, `up` \[*`options`*\]

Update Homebrew, refresh formula and cask data and run any required migrations.

`--auto-update`

: Run on auto-updates (e.g. before `brew install`). Skips some slower steps.

`-f`, `--force`

: Always do a slower, full update check (even if unnecessary).

`-v`, `--verbose`

: Print the directories checked and `git` operations performed.

`-d`, `--debug`

: Display a trace of all shell commands as they are executed.

### `update-if-needed`

Runs `brew update --auto-update` only if needed. This is a good replacement for
`brew update` in scripts where you want the no-op case to be both possible and
really fast.

### `update-reset` \[*`repository`* ...\]

Fetch and reset the specified repositories. With no arguments, reset Homebrew
and all taps. Homebrew itself resets to its latest release tag, or to
`origin/HEAD` in developer mode.

*Note:* this discards uncommitted changes and commits on the branch being reset.
To keep them, commit them to a new branch first.

### `upgrade` \[*`options`*\] \[*`installed_formula`*\|*`installed_cask`* ...\]

Upgrade outdated, unpinned packages using their original installation options
and any additional formula options. Specify *`formula`* or *`cask`* names to
limit the upgrade to those packages. See `pin` and `unpin`.

Homebrew upgrades outdated dependants and reinstalls those with broken library
links. Set `HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK=1` to skip this check.

Homebrew runs `brew cleanup` for the upgraded packages and, every
`$HOMEBREW_CLEANUP_PERIODIC_FULL_DAYS` days, for all packages. Set
`HOMEBREW_NO_INSTALL_CLEANUP=1` to skip automatic cleanup.

In a terminal, Homebrew asks for confirmation if the plan includes packages you
did not name. With no names, it asks before any upgrades. It skips the prompt in
non-interactive sessions.

`-d`, `--debug`

: If brewing fails, open an interactive debugging session with access to IRB or
  a shell inside the temporary build directory.

`--display-times`

: Print install times for each package at the end of the run. Enabled by default
  if `$HOMEBREW_DISPLAY_INSTALL_TIMES` is set.

`-f`, `--force`

: Install formulae without checking for previously installed keg-only or
  non-migrated versions. When installing casks, overwrite existing files
  (binaries and symlinks are excluded, unless originally from the same cask).

`-v`, `--verbose`

: Print the verification and post-install steps.

`-n`, `--dry-run`

: Show what would be upgraded without upgrading anything.

`--minimum-version`

: Only upgrade a named formula or cask with an installed version below the given
  minimum version.

`--vulnerable`

: Only select outdated formulae with open vulnerabilities from OSV.dev. Stop if
  any candidate cannot be reliably scanned. Implies `--formula`; dependencies
  and dependants may also be upgraded. The available version is not guaranteed
  to fix every finding.

`--severity`

: Only select findings at or above `low`, `medium`, `high` or `critical`.

`-y`, `--no-ask`

: Skip the confirmation prompt. Enabled by default if `$HOMEBREW_NO_ASK` is set.

`--formula`

: Treat all named arguments as formulae. If no named arguments are specified,
  upgrade only outdated formulae.

`-s`, `--build-from-source`

: Compile *`formula`* from source even if a bottle is available.

`-i`, `--interactive`

: Download and patch *`formula`*, then open a shell. This allows the user to run
  `./configure --help` and otherwise determine how to turn the software package
  into a Homebrew package. If *`formula`* has a `fetch` block, first open a
  shell with network access after it runs.

`--force-bottle`

: Install from a bottle if it exists for the current or newest version of macOS,
  even if it would not normally be used for installation.

`--fetch-HEAD`

: Fetch the upstream repository to detect if the HEAD installation of the
  formula is outdated. Otherwise, the repository's HEAD will only be checked for
  updates when a new stable or development version has been released.

`--keep-tmp`

: Retain the temporary files created during installation.

`--debug-symbols`

: Generate debug symbols on build. Source will be retained in a cache directory.

`--overwrite`

: Delete files that already exist in the prefix while linking.

`--cask`

: Treat all named arguments as casks. If no named arguments are specified,
  upgrade only outdated casks.

`--skip-cask-deps`

: Skip installing cask dependencies.

`--no-quit`

: Prevent running cask applications from being quit during upgrade. Enabled by
  default if `$HOMEBREW_NO_UPGRADE_QUIT_CASKS` is set.

`-g`, `--greedy`

: Also include casks with `version :latest` and `auto_updates true` casks that
  would otherwise be skipped. Enabled by default if `$HOMEBREW_UPGRADE_GREEDY`
  is set.

`--greedy-latest`

: Also include casks with `version :latest`.

`--greedy-auto-updates`

: Also include `auto_updates true` casks that would otherwise be skipped.

`--[no-]binaries`

: Disable/enable linking of helper executables (default: enabled).

`--require-sha`

: Require all casks to have a checksum.

### `uses` \[*`options`*\] *`formula`* \[...\]

Show formulae and casks that specify *`formula`* as a dependency; that is, show
dependents of *`formula`*. When given multiple formula arguments, show the
intersection of formulae that use *`formula`*. By default, `uses` shows all
formulae and casks that specify *`formula`* as a required or recommended
dependency for their stable builds.

*Note:* `--missing` and `--skip-recommended` have precedence over `--include-*`.

`--recursive`

: Resolve more than one level of dependencies.

`--installed`

: Only list formulae and casks that are currently installed.

`--missing`

: Only list formulae and casks that are not currently installed.

`--include-implicit`

: Include formulae that have *`formula`* as an implicit dependency for
  downloading and unpacking source files.

`--include-build`

: Include formulae that specify *`formula`* as a `:build` dependency.

`--include-test`

: Include formulae that specify *`formula`* as a `:test` dependency.

`--include-optional`

: Include formulae that specify *`formula`* as an `:optional` dependency.

`--skip-recommended`

: Skip all formulae that specify *`formula`* as a `:recommended` dependency.

`--formula`

: Include only formulae.

`--cask`

: Include only casks.

### `version-install` *`formula`*\[@*`version`*\] \[*`version`*\]

Extract a specific *`version`* of *`formula`* into a personal tap and install
it. The default tap is *`user`*/versions. *`user`* uses the GitHub username if
available and the local username otherwise.

### `vulns` \[*`options`*\] \[*`formula`* ...\]

Check *`formula`* for known security vulnerabilities using the OSV.dev database.

With no arguments, all installed formulae are checked. Casks and packages
installed by other package managers are not scanned.

`-d`, `--deps`

: Also check the dependencies of named formulae.

`--no-ignore-patches`

: Report vulnerabilities even when a formula patch resolves them.

`--brewfile`

: Check formulae listed in a Brewfile. Defaults to `./Brewfile`; use
  `--brewfile=`*`path`* to specify another.

`--fix-available`

: Only report vulnerabilities that have a released version fix available.
  Shortcut for `--fix-type=released`.

`--no-fix-available`

: Only report vulnerabilities that do not have a released version fix available
  (includes unreleased commit SHA patches). Shortcut for
  `--fix-type=unreleased`.

`--fix-type`

: Filter findings by fix type: `released` (official version release), `patch`
  (unreleased commit SHA), `any` (either), `none` (neither), `unreleased` (no
  released version fix).

`--list-skipped`

: List packages skipped due to missing or unsupported source URL.

`-s`, `--severity`

: Only report findings at or above: `low`, `medium`, `high`, `critical`.

`-m`, `--max-summary`

: Truncate summaries to *`n`* characters (default 60, 0 for no limit).

`-j`, `--json`

: Output findings and scan coverage as JSON. A complete scan does not guarantee
  the absence of vulnerabilities.

### `which-formula` \[`--explain`\] *`command`* \[...\]

List formulae that provide a *`command`*.

`--explain`

: Show how to install *`command`* with Homebrew.

### `--cache` \[*`options`*\] \[*`formula`*\|*`cask`* ...\]

Display Homebrew's download cache. See also `$HOMEBREW_CACHE`.

If a *`formula`* or *`cask`* is provided, display the file or directory used to
cache it.

`--os`

: Show cache file for the given operating system. (Pass `all` to show cache
  files for all operating systems.)

`--arch`

: Show cache file for the given CPU architecture. (Pass `all` to show cache
  files for all architectures.)

`-s`, `--build-from-source`

: Show the cache file used when building from source.

`--force-bottle`

: Show the cache file used when pouring a bottle.

`--bottle-tag`

: Show the cache file used when pouring a bottle for the given tag.

`--HEAD`

: Show the cache file used when building from HEAD.

`--formula`

: Only show cache files for formulae.

`--cask`

: Only show cache files for casks.

### `--caskroom` \[*`cask`* ...\]

Display Homebrew's Caskroom path.

If *`cask`* is provided, display the location in the Caskroom where *`cask`*
would be installed, without any sort of versioned directory as the last path.

### `--cellar` \[*`formula`* ...\]

Show the Cellar this installation uses. Homebrew uses `$(brew
--repository)/Cellar` if it exists and `$(brew --prefix)/Cellar` otherwise.

With a *`formula`* name, show its directory in the Cellar without a version
number.

### `--env`, `environment` \[`--shell=`\] \[`--plain`\] \[*`formula`* ...\]

Summarise Homebrew's build environment as a plain list.

If the command's output is sent through a pipe and no shell is specified, the
list is formatted for export to `bash`(1) unless `--plain` is passed.

`--shell`

: Generate a list of environment variables for the specified shell, or
  `--shell=auto` to detect the current shell.

`--plain`

: Generate plain output even when piped.

### `--prefix` \[`--unbrewed`\] \[`--installed`\] \[*`formula`* ...\]

Display Homebrew's install path. *Default:*

* macOS ARM: `/opt/homebrew`
* macOS Intel: `/usr/local`
* Linux: `/home/linuxbrew/.linuxbrew`

If *`formula`* is provided, display the location where *`formula`* is or would
be installed.

When invoked with `sudo`, this command trusts the Homebrew prefix owner to run
arbitrary code as root: they can modify `brew` itself and the code it loads.
Only use `sudo` if you trust the prefix owner.

`--unbrewed`

: List files in Homebrew's prefix not installed by Homebrew.

`--installed`

: Outputs nothing and returns a failing status code if *`formula`* is not
  installed.

### `--repository`, `--repo` \[*`tap`* ...\]

Show the location of Homebrew's `git`(1) repository. With a tap name, show the
directory for *`user`*`/`*`repo`*.

### `--taps`

Display the path to Homebrew’s Taps directory.

### `--version`, `-v`

Print the version numbers of Homebrew, Homebrew/homebrew-core and
Homebrew/homebrew-cask (if tapped) to standard output.

## DEVELOPER COMMANDS

### `audit` \[*`options`*\] \[*`formula`*\|*`cask`* ...\]

Check *`formula`* or *`cask`* for Homebrew coding style violations. This should
be run before submitting a new formula or cask. If no *`formula`* or *`cask`*
are provided, check all locally available formulae and casks and skip style
checks. Will exit with a non-zero status if any errors are found.

`--os`

: Audit the given operating system. (Pass `all` to audit all operating systems.)

`--arch`

: Audit the given CPU architecture. (Pass `all` to audit all architectures.)

`--strict`

: Run additional, stricter style checks.

`--git`

: Run additional, slower style checks that navigate the Git repository.

`--online`

: Run additional, slower style checks that require a network connection.

`--installed`

: Only check formulae and casks that are currently installed.

`--new`

: Run various additional style checks to determine if a new formula or cask is
  eligible for Homebrew. This should be used when creating new formulae or casks
  and implies `--strict` and `--online`.

`--changed`

: Check files that were changed from the `main` branch.

`--tap`

: Check formulae and casks within the given tap, specified as
  *`user`*`/`*`repo`*.

`--fix`

: Fix style violations automatically using RuboCop's auto-correct feature. When
  passed with `--online` for casks, also correct the `depends_on macos:` stanza
  and the case of artifact stanzas.

`--display-filename`

: Prefix every line of output with the file or formula name being audited, to
  make output easy to grep.

`--skip-style`

: Skip running non-RuboCop style checks. Useful if you plan on running `brew
  style` separately. Enabled by default unless a formula is specified by name.

`-D`, `--audit-debug`

: Enable debugging and profiling of audit methods.

`--only`

: Specify a comma-separated *`method`* list to only run the methods named
  `audit_`*`method`*.

`--except`

: Specify a comma-separated *`method`* list to skip running the methods named
  `audit_`*`method`*.

`--only-cops`

: Specify a comma-separated *`cops`* list to check for violations of only the
  listed RuboCop cops.

`--except-cops`

: Specify a comma-separated *`cops`* list to skip checking for violations of the
  listed RuboCop cops.

`--formula`

: Treat all named arguments as formulae.

`--cask`

: Treat all named arguments as casks.

### `benchmark` \[`--exec`\] \[`--runs=`\] *`formula`* \[...\]

Benchmark this `brew` with `hyperfine`, installing `hyperfine` first if it is
missing. Each of the metadata-cold, archive-cold, archive-warm and fully-warm
`brew install` workloads is measured separately, as are the metadata-cold,
archive-cold and archive-warm `brew fetch` workloads for each of 1, 10, 50 and
100 *`formula`*e that are available: pass 100 *`formula`*e for full coverage and
fewer for a shorter run.

The first *`formula`* is used for the install workloads: its dependencies are
installed once up front and left behind. All *`formula`*e must initially be
uninstalled and the archive-cold workloads re-download every bottle in the
batch. Mean wall times and `$HOMEBREW_PHASE_TIMINGS` phase totals are printed
and written to `benchmark/results.json`.

`--exec`

: Run `hyperfine` with the arguments given after `--` instead of Homebrew's own
  workloads, e.g. `brew benchmark --exec -- 'brew --version'`.

`--runs`

: Number of repetitions of each workload. Defaults to 3.

### `bottle` \[*`options`*\] *`installed_formula`*\|*`file`* \[...\]

Generate a bottle (binary package) from a formula that was installed with
`--build-bottle`. If the formula specifies a rebuild version, it will be
incremented in the generated DSL. Passing `--keep-old` will attempt to keep it
at its original value, while `--no-rebuild` will remove it.

`--skip-relocation`

: Do not check if the bottle can be marked as relocatable.

`--force-core-tap`

: Build a bottle even if *`formula`* is not in `homebrew/core` or any installed
  taps.

`--no-rebuild`

: If the formula specifies a rebuild version, remove it from the generated DSL.

`--keep-old`

: If the formula specifies a rebuild version, attempt to preserve its value in
  the generated DSL.

`--json`

: Write bottle information to a JSON file, which can be used as the value for
  `--merge`.

`--merge`

: Generate an updated bottle block for a formula and optionally merge it into
  the formula file. Instead of a formula name, requires the path to a JSON file
  generated with `brew bottle --json` *`formula`*.

`--write`

: Write changes to the formula file. A new commit will be generated unless
  `--no-commit` is passed.

`--no-commit`

: When passed with `--write`, a new commit will not generated after writing
  changes to the formula file.

`--only-json-tab`

: When passed with `--json`, the tab will be written to the JSON file but not
  the bottle.

`--no-all-checks`

: Don't try to create an `all` bottle or stop a no-change upload.

`--root-url`

: Use the specified *`URL`* as the root of the bottle's URL instead of
  Homebrew's default.

`--root-url-using`

: Use the specified download strategy class for downloading the bottle's URL
  instead of Homebrew's default.

### `bump` \[*`options`*\] \[*`formula`*\|*`cask`* ...\]

Displays out-of-date packages and the latest version available. If the returned
current and livecheck versions differ or when querying specific packages, also
displays whether a pull request has been opened with the URL.

`--full-name`

: Print formulae/casks with fully-qualified names.

`--no-pull-requests`

: Do not retrieve pull requests from GitHub.

`--no-autobump`

: Ignore formulae/casks in autobump list (official repositories only).

`--formula`

: Check only formulae.

`--cask`

: Check only casks.

`--repology`

: Use Repology to check for outdated packages.

`--tap`

: Check formulae and casks within the given tap, specified as
  *`user`*`/`*`repo`*.

`--installed`

: Check formulae and casks that are currently installed.

`--no-fork`

: Don't try to fork the repository.

`--open-pr`

: Open a pull request for the new version if none have been opened yet.

`--write-pr-to`

: With `--formula` or `--cask`, write one JSON file per proposed pull request in
  *`directory`* for later publication.

`--start-with`

: Letter or word that the list of package results should alphabetically follow.

`--bump-synced`

: Bump additional formulae marked as synced with the given formulae.

### `bump-cask-pr` \[*`options`*\] *`cask`*

Create a pull request to update *`cask`* with a new version.

A best effort to determine the *`SHA-256`* will be made if the value is not
supplied by the user.

`-n`, `--dry-run`

: Print what would be done rather than doing it.

`--write-pr-to`

: Write the proposed cask changes and pull request details as JSON in
  *`directory`* for publication in a separate step.

`--write-only`

: Make the expected file modifications without taking any Git actions.

`--commit`

: When passed with `--write-only`, generate a new commit after writing changes
  to the cask file.

`--no-audit`

: Don't run `brew audit` before opening the PR.

`--no-style`

: Don't run `brew style --fix` before opening the PR.

`--no-browse`

: Print the pull request URL instead of opening in a browser.

`--no-fork`

: Don't try to fork the repository.

`--version`

: Specify the new *`version`* for the cask.

`--version-arm`

: Specify the new cask *`version`* for macOS on ARM.

`--version-intel`

: Specify the new cask *`version`* for macOS on Intel.

`--version-linux-arm`

: Specify the new cask *`version`* for Linux on ARM.

`--version-linux-intel`

: Specify the new cask *`version`* for Linux on Intel.

`--message`

: Prepend *`message`* to the default pull request message.

`--url`

: Specify the *`URL`* for the new download.

`--sha256`

: Specify the *`SHA-256`* checksum of the new download.

`--fork-org`

: Use the specified GitHub organisation for forking.

### `bump-compatibility-version` \[*`options`*\] *`formula`* \[...\]

Create a commit to increment the compatibility\_version of *`formula`*. If no
compatibility\_version is present, "compatibility\_version 1" will be added.

`-n`, `--dry-run`

: Print what would be done rather than doing it.

`--write-only`

: Make the expected file modifications without taking any Git actions.

`--message`

: Append *`message`* to the default commit message.

### `bump-formula-pr` \[*`options`*\] \[*`formula`*\]

Create a pull request to update *`formula`* with a new URL or a new tag.

If a *`URL`* is specified, the *`SHA-256`* checksum of the new download should
also be specified. A best effort to determine the *`SHA-256`* will be made if
not supplied by the user.

If a *`tag`* is specified, the Git commit *`revision`* corresponding to that tag
should also be specified. A best effort to determine the *`revision`* will be
made if the value is not supplied by the user.

If a *`version`* is specified, a best effort to determine the *`URL`* and
*`SHA-256`* or the *`tag`* and *`revision`* will be made if both values are not
supplied by the user.

*Note:* this command cannot be used to transition a formula from a
URL-and-SHA-256 style specification into a tag-and-revision style specification,
nor vice versa. It must use whichever style specification the formula already
uses.

`-n`, `--dry-run`

: Print what would be done rather than doing it.

`--write-pr-to`

: Write the proposed formula changes and pull request details as JSON in
  *`directory`* for publication in a separate step.

`--write-only`

: Make the expected file modifications without taking any Git actions.

`--commit`

: When passed with `--write-only`, generate a new commit after writing changes
  to the formula file.

`--no-audit`

: Don't run `brew audit` before opening the PR.

`--strict`

: Run `brew audit --strict` before opening the PR.

`--online`

: Run `brew audit --online` before opening the PR.

`--no-browse`

: Print the pull request URL instead of opening in a browser.

`--no-fork`

: Don't try to fork the repository.

`--mirror`

: Use the specified *`URL`* as a mirror URL. If *`URL`* is a comma-separated
  list of URLs, multiple mirrors will be added.

`--fork-org`

: Use the specified GitHub organisation for forking.

`--version`

: Use the specified *`version`* to override the value parsed from the URL or
  tag. Note that `--version=0` can be used to delete an existing version
  override from a formula if it has become redundant.

`--message`

: Prepend *`message`* to the default pull request message.

`--url`

: Specify the *`URL`* for the new download. If a *`URL`* is specified, the
  *`SHA-256`* checksum of the new download should also be specified.

`--sha256`

: Specify the *`SHA-256`* checksum of the new download.

`--tag`

: Specify the new git commit *`tag`* for the formula.

`--revision`

: Specify the new commit *`revision`* corresponding to the specified git *`tag`*
  or specified *`version`*.

`-f`, `--force`

: Remove all mirrors if `--mirror` was not specified.

`--install-dependencies`

: Install missing dependencies required to update resources.

`--python-package-name`

: Use the specified *`package-name`* when finding Python resources for
  *`formula`*. If no package name is specified, it will be inferred from the
  formula's stable URL.

`--python-extra-packages`

: Include these additional Python packages when finding resources.

`--python-exclude-packages`

: Exclude these Python packages when finding resources.

### `bump-revision` \[*`options`*\] *`formula`* \[...\]

Create a commit to increment the revision of *`formula`*. If no revision is
present, "revision 1" will be added.

`-n`, `--dry-run`

: Print what would be done rather than doing it.

`--remove-bottle-block`

: Remove the bottle block in addition to bumping the revision.

`--write-only`

: Make the expected file modifications without taking any Git actions.

`--message`

: Append *`message`* to the default commit message.

### `bump-unversioned-casks` \[*`options`*\] *`cask`*\|*`tap`* \[...\]

Check all casks with unversioned URLs in a given *`tap`* for updates.

`-n`, `--dry-run`

: Do everything except caching state and opening pull requests.

`--limit`

: Maximum runtime in minutes.

`--state-file`

: File for caching state.

### `cat` \[`--formula`\] \[`--cask`\] *`formula`*\|*`cask`* \[...\]

Display the source of a *`formula`* or *`cask`*.

`--formula`

: Treat all named arguments as formulae.

`--cask`

: Treat all named arguments as casks.

### `contributions` \[`--user=`\] \[`--repositories=`\] \[`--quarter=`\] \[`--from=`\] \[`--to=`\] \[`--csv`\] \[`--maintainer-report-csv`\]

Summarise contributions to Homebrew repositories.

`--user`

: Specify a comma-separated list of GitHub usernames or email addresses to find
  contributions from. Omitting this flag searches Homebrew maintainers and
  requires access to the `Homebrew/maintainers` team. With
  `--maintainer-report-csv`, only matching period-end Maintainers are included.

`--repositories`

: Specify a comma-separated list of repositories to search. All repositories
  must be under the same user or organisation. Omitting this flag, or specifying
  `--repositories=primary`, searches only the main repositories:
  `Homebrew/brew`, `Homebrew/homebrew-core`, `Homebrew/homebrew-cask`.

`--organisation`

: Specify the organisation to populate sources repositories from. Omitting this
  flag searches the Homebrew primary repositories.

`--team`

: Specify the team to populate users from. The first part of the team name will
  be used as the organisation.

`--quarter`

: Homebrew contributions quarter to search (1-4). Omitting this flag searches
  the past year. If `--from` or `--to` are set, they take precedence.

`--from`

: Date (ISO 8601 format) to start searching contributions. Omitting this flag
  searches the past year.

`--to`

: Date (ISO 8601 format) to stop searching contributions.

`--csv`

: Print a CSV of contributions across repositories over the time period.

`--maintainer-report-csv`

: Print a CSV of Maintainer and Lead Maintainer activity criteria using fetched
  Git histories, verified GitHub approvals and issue closures for the Homebrew
  governance quarter, for example `--maintainer-report-csv=2026-2`.
  Alternatively, omit the value and set `--from` and `--to` for any reporting
  period. Also write it in the current directory as
  `brew-contributions-FROM-to-TO.csv`, or
  `brew-contributions-FROM-to-TO-USER.csv` when filtered with `--user`, beside a
  matching `.md` summary of activity in the latest completed and current
  quarters with each Maintainer's numerical gap. Only Maintainers listed at the
  end of that period are included. Activity checks use the latest completed
  governance quarter; role recommendations use up to four full quarters of
  reports. Counts are capped at 500 per repository and contribution type. Merge
  and approval checks stop once the activity thresholds are met. Historical
  reports using older criteria must be regenerated. Completed-period GitHub
  searches are cached in Homebrew's cache and removed by normal cache pruning.
  `YEAR-1` is December of the previous year through February, `YEAR-2` is March
  through May, `YEAR-3` is June through August and `YEAR-4` is September through
  November.

`--maintainer-exempt`

: GitHub usernames exempt from Maintainer inactivity removal, such as Security
  Team members. Lead Maintainer activity requirements still apply.

### `create` \[*`options`*\] *`URL`*

Generate a formula or, with `--cask`, a cask for the downloadable file at
*`URL`* and open it in the editor. Homebrew will attempt to automatically derive
the formula name and version, but if it fails, you'll have to make your own
template. The `wget` formula serves as a simple example. For the complete API,
see: <https://docs.brew.sh/rubydoc/Formula>

`--autotools`

: Create a basic template for an Autotools-style build.

`--cabal`

: Create a basic template for a Cabal build.

`--cask`

: Create a basic template for a cask.

`--cmake`

: Create a basic template for a CMake-style build.

`--crystal`

: Create a basic template for a Crystal build.

`--go`

: Create a basic template for a Go build.

`--meson`

: Create a basic template for a Meson-style build.

`--node`

: Create a basic template for a Node build.

`--perl`

: Create a basic template for a Perl build.

`--python`

: Create a basic template for a Python build.

`--ruby`

: Create a basic template for a Ruby build.

`--rust`

: Create a basic template for a Rust build.

`--zig`

: Create a basic template for a Zig build.

`--no-fetch`

: Homebrew will not download *`URL`* to the cache and will thus not add its
  SHA-256 to the formula for you, nor will it check the GitHub API for GitHub
  projects (to fill out its description and homepage).

`--HEAD`

: Indicate that *`URL`* points to the package's repository rather than a file.

`--set-name`

: Explicitly set the *`name`* of the new formula or cask.

`--set-version`

: Explicitly set the *`version`* of the new formula or cask.

`--set-license`

: Explicitly set the *`license`* of the new formula.

`--tap`

: Generate the new formula within the given tap, specified as
  *`user`*`/`*`repo`*.

`-f`, `--force`

: Ignore errors for disallowed formula names and names that shadow aliases.

### `debugger` \[`--open`\] *`command`* \[...\]

Run the specified Homebrew command in debug mode.

To pass flags to the command, use `--` to separate them from the `brew` flags.
For example: `brew debugger -- list --formula`.

`-O`, `--open`

: Start remote debugging over a Unix socket.

### `edit` \[*`options`*\] \[*`formula`*\|*`cask`*\|*`tap`* ...\]

Open a *`formula`*, *`cask`* or *`tap`* in the editor set by `$EDITOR` or
`$HOMEBREW_EDITOR`, or open the Homebrew repository for editing if no argument
is provided.

`--formula`

: Treat all named arguments as formulae.

`--cask`

: Treat all named arguments as casks.

`--print-path`

: Print the file path to be edited, without opening an editor.

### `extract` \[`--version=`\] \[`--git-revision=`\] \[`--force`\] *`formula`* *`tap`*

Look through repository history to find the most recent version of *`formula`*
and create a copy in *`tap`*. Specifically, the command will create the new
formula file at *`tap`*`/Formula/`*`formula`*`@`*`version`*`.rb`. If the tap is
not installed yet, attempt to install/clone the tap before continuing. To
extract a formula from a tap that is not `homebrew/core` use its fully-qualified
form of *`user`*`/`*`repo`*`/`*`formula`*.

`--git-revision`

: Search for the specified *`version`* of *`formula`* starting at *`revision`*
  instead of HEAD.

`--version`

: Extract the specified *`version`* of *`formula`* instead of the most recent.

`-f`, `--force`

: Overwrite the destination formula if it already exists.

### `find-appcast` *`app_path`*

Find the appcast of the app bundle at *`app_path`*, for use in a cask
`livecheck` block.

Checks for a Sparkle `SUFeedURL` and Electron Builder update metadata.

### `formula` *`formula`* \[...\]

Display the path where *`formula`* is located.

### `generate-cask-token` *`app_or_name`*

Generate a cask token, filename and header line for an application, following
the token conventions described in the Cask Cookbook.

The argument may be either a path to an application bundle (e.g.
`/Applications/Example App.app`) or the vendor's name for the software (e.g.
`Example App`).

### `generate-man-completions` \[`--no-exit-code`\]

Generate Homebrew's manpages and shell completions.

`--no-exit-code`

: Exit with code 0 even if no changes were made.

### `generate-zap` \[`--name`\] *`cask_or_name`*

Generate a `zap` stanza for a cask by scanning the system for associated files
and directories.

Accepts a cask token (e.g. `firefox`) or, with `--name`, a raw application name
string (e.g. `Firefox`). When a cask token is given, the application name is
resolved from the cask's `app` artifact.

The target application should have been launched at least once so that
preference files and caches exist on disk.

Outputs `trash`, `delete` and `rmdir` directives suitable for pasting into a
cask definition, or `zap :not_required` if nothing is found.

`--name`

: Treat the argument as a raw application name instead of a cask token. Also
  matches the app's bundle identifier if it is installed in `/Applications`.

### `install-bundler-gems` \[`--groups=`\] \[`--add-groups=`\]

Install Homebrew's Bundler gems.

`--groups`

: Installs the specified comma-separated list of gem groups (default: last
  used). Replaces any previously installed groups.

`--add-groups`

: Installs the specified comma-separated list of gem groups, in addition to
  those already installed.

### `irb` \[`--examples`\]

Enter the interactive Homebrew Ruby shell.

`--examples`

: Show several examples.

### `lgtm` \[`--online`\]

Run `brew typecheck`, `brew style --changed` and the relevant `brew tests`,
`brew audit` and `brew test` checks in one go.

`--online`

: Run additional, slower checks that require a network connection.

### `linkage` \[*`options`*\] \[*`installed_formula`* ...\]

Check the library links from the given *`formula`* kegs. If no *`formula`* are
provided, check all kegs. Raises an error if run on uninstalled formulae.

`--test`

: Show only missing libraries and exit with a non-zero status if any missing
  libraries are found.

`--strict`

: Exit with a non-zero status if any undeclared dependencies with linkage are
  found.

`--reverse`

: For every library that a keg references, print its dylib path followed by the
  binaries that link to it.

`--cached`

: Print the cached linkage values stored in `$HOMEBREW_CACHE`, set by a previous
  `brew linkage` run.

### `livecheck`, `lc` \[*`options`*\] \[*`formula`*\|*`cask`* ...\]

Check for newer versions of formulae and/or casks from upstream. If no formula
or cask argument is passed, the list of formulae and casks to check is taken
from `$HOMEBREW_LIVECHECK_WATCHLIST` or
`${XDG_CONFIG_HOME}/homebrew/livecheck_watchlist.txt` if `$XDG_CONFIG_HOME` is
set or `~/.homebrew/livecheck_watchlist.txt` otherwise.

`--full-name`

: Print formulae and casks with fully-qualified names.

`--tap`

: Check formulae and casks within the given tap, specified as
  *`user`*`/`*`repo`*.

`--installed`

: Check formulae and casks that are currently installed.

`--newer-only`

: Show the latest version only if it's newer than the current formula or cask
  version.

`--json`

: Output information in JSON format.

`-r`, `--resources`

: Also check resources for formulae.

`-q`, `--quiet`

: Suppress warnings, don't print a progress bar for JSON output.

`--formula`

: Only check formulae.

`--cask`

: Only check casks.

`--extract-plist`

: Enable checking multiple casks with ExtractPlist strategy.

`--autobump`

: Include packages that are autobumped by BrewTestBot. By default these are
  skipped.

### `prof` \[*`options`*\] *`command`* \[...\]

Run Homebrew with a Ruby profiler. For example, `brew prof readall`.

`--stackprof`

: Use `stackprof` instead of `ruby-prof` (the default).

`--vernier`

: Use `vernier` instead of `ruby-prof` (the default).

`--timings`

: Record machine-readable timings for Homebrew command phases.

### `rubocop`

Installs, configures and runs Homebrew's `rubocop`.

### `ruby` \[*`options`*\] (`-e` *`text`*\|*`file`*)

Run a Ruby instance with Homebrew's libraries loaded. For example, `brew ruby -e
"puts :gcc.f.deps"` or `brew ruby script.rb`.

Run e.g. `brew ruby -- --version` to pass arbitrary arguments to `ruby`.

`-r`

: Load a library using `require`.

`-e`

: Execute the given text string as a script.

### `rubydoc` \[`--only-public`\] \[`--open`\]

Generate Homebrew's RubyDoc documentation.

`--only-public`

: Only generate public API documentation.

`--open`

: Open generated documentation in a browser.

### `sh` \[*`options`*\] \[*`file`*\]

Enter an interactive shell for Homebrew's build environment. Use
years-battle-hardened build logic to help your `./configure && make && make
install` and even your `gem install` succeed. Especially handy if you run
Homebrew in an Xcode-only configuration since it adds tools like `make` to your
`$PATH` which build systems would not find otherwise.

With `--ruby`, enter an interactive shell for Homebrew's Ruby environment. This
sets up the correct Ruby paths, `$GEM_HOME` and bundle configuration used by
Homebrew's development tools. The environment includes gems from the installed
groups, making tools like RuboCop, Sorbet and RSpec available via `bundle exec`.

`-r`, `--ruby`

: Set up Homebrew's Ruby environment.

`--env`

: Use the standard `$PATH` instead of superenv's when `std` is passed.

`-c`, `--cmd`

: Execute commands in a non-interactive shell.

### `style` \[*`options`*\] \[*`file`*\|*`tap`*\|*`formula`*\|*`cask`* ...\]

Check formulae or files for conformance to Homebrew style guidelines.

Lists of *`file`*, *`tap`* and *`formula`* may not be combined. If none are
provided, `style` will run style checks on the whole Homebrew library, including
core code and all formulae.

`--fix`

: Fix style violations automatically using RuboCop's auto-correct feature.

`--todo`

: Add `rubocop:todo` comments for RuboCop violations that remain after
  auto-correction. Requires `--fix`.

`--reset-cache`

: Reset the RuboCop cache.

`--changed`

: Check files that were changed from the `main` branch.

`--formula`

: Treat all named arguments as formulae.

`--cask`

: Treat all named arguments as casks.

`--only-cops`

: Specify a comma-separated *`cops`* list to check for violations of only the
  listed RuboCop cops.

`--except-cops`

: Specify a comma-separated *`cops`* list to skip checking for violations of the
  listed RuboCop cops.

### `tap-new` \[*`options`*\] *`user`*`/`*`repo`*

Generate a new tap with GitHub Actions workflows for testing formulae and casks.

`--no-git`

: Don't initialise a Git repository for the tap.

`--branch`

: Initialise a Git repository and set up GitHub Actions workflows with the
  specified branch name (default: `main`).

`--github-packages`

: Upload bottles to GitHub Packages, each with a build provenance attestation.
  This is the default.

`--github-releases`

: Upload bottles to GitHub Releases instead, without an attestation that `brew`
  can verify.

`--private`

: Generate workflows for a private repository, which attest nothing: `brew`
  cannot verify the attestations that GitHub signs for a private repository.

### `test` \[*`options`*\] *`installed_formula`* \[...\]

Run the test method provided by an installed formula. There is no standard
output or return code, but generally it should notify the user if something is
wrong with the installed formula.

*Example:* `brew install jruby && brew test jruby`

`-f`, `--force`

: Test formulae even if they are unlinked.

`--HEAD`

: Test the HEAD version of a formula.

`--keep-tmp`

: Retain the temporary files created for the test.

`--retry`

: Retry if a testing fails.

### `test-bot` \[*`options`*\] \[*`formula`*\|*`cask`*\]

Tests the full lifecycle of a Homebrew change to a tap (Git repository). For
example, for a GitHub Actions pull request that changes a formula `brew
test-bot` will ensure the system is cleaned and set up to test the formula,
install the formula, run various tests and checks on it, bottle (package) the
binaries and test formulae that depend on it to ensure they aren't broken by
these changes.

For cask changes, it fetches and audits the cask, then tests installation and
uninstallation on supported platforms.

Only supports GitHub Actions as a CI provider. This is because Homebrew uses
GitHub Actions and it's freely available for public and private use with macOS
and Linux workers.

`--dry-run`

: Print what would be done rather than doing it.

`--cleanup`

: Clean all state from the Homebrew directory. Use with care.

`--skip-setup`

: Don't check if the local system is set up correctly.

`--build-from-source`

: Build from source rather than building bottles.

`--build-dependents-from-source`

: Build a limited set of dependents from source in addition to testing bottles.
  Up to 10 per formula per shard, prioritising popular dependents in a sharded
  group.

`--junit`

: generate a JUnit XML test results file.

`--keep-old`

: Run `brew bottle --keep-old` to build new bottles for a single platform.

`--skip-relocation`

: Run `brew bottle --skip-relocation` to build new bottles that don't require
  relocation.

`--only-json-tab`

: Run `brew bottle --only-json-tab` to build new bottles that do not contain a
  tab.

`--local`

: Ask Homebrew to write verbose logs under `./logs/` and set `$HOME` to
  `./home/`

`--tap`

: Use the given tap. Defaults to the current tap, or the core tap for syntax
  checking.

`--fail-fast`

: Immediately exit on a failing step.

`-v`, `--verbose`

: Print test step output in real time. Has the side effect of passing output as
  raw bytes instead of re-encoding in UTF-8.

`--test-default-formula`

: Use a default testing formula when not building a tap and no other formulae
  are specified.

`--root-url`

: Use the specified *`URL`* as the root of the bottle's URL instead of
  Homebrew's default.

`--git-name`

: Set the Git author/committer names to the given name.

`--git-email`

: Set the Git author/committer email to the given email.

`--publish`

: Publish the uploaded bottles.

`--skip-online-checks`

: Skip online audit checks and livecheck, including for new packages.

`--skip-new`

: Don't pass `--new` to `brew audit` for new packages.

`--skip-new-strict`

: Don't pass `--strict` to `brew audit` for new packages.

`--skip-dependents`

: Don't test any dependents.

`--skip-livecheck`

: Skip livecheck for formulae and casks.

`--skip-checksum-only-audit`

: Don't audit checksum-only changes.

`--skip-stable-version-audit`

: Don't audit the stable version.

`--skip-revision-audit`

: Don't audit the revision.

`--except`

: Skip the listed `brew audit` methods for formulae and casks.

`--only-cleanup-before`

: Only run the pre-cleanup step. Needs `--cleanup`, except in GitHub Actions.

`--only-setup`

: Only run the local system setup check step.

`--only-tap-syntax`

: Only run the tap syntax check step.

`--stable`

: Only run the tap syntax checks needed on stable brew.

`--only-casks`

: Only fetch, audit and test changed or named casks.

`--skip-install`

: With `--only-casks`, fetch and audit casks without installing them.

`--only-formulae`

: Only run the formulae steps.

`--only-packages-detect`

: Only detect added, modified and deleted formulae and casks.

`--only-formulae-dependents`

: Only run the formulae dependents steps.

`--only-bottles-fetch`

: Only run the bottles fetch steps. This optional post-upload test checks that
  all the bottles were uploaded correctly. It is not run unless requested and
  only needs to be run on a single machine. The bottle commit to be tested must
  be on the tested branch.

`--only-cleanup-after`

: Only run the post-cleanup step. Needs `--cleanup`, except in GitHub Actions.

`--testing-formulae`

: Use these testing formulae rather than running package detection.

`--added-formulae`

: Use these added formulae rather than running package detection.

`--deleted-formulae`

: Use these deleted formulae rather than running package detection.

`--testing-casks`

: Use these testing casks rather than running package detection.

`--added-casks`

: Treat these testing casks as newly added.

`--skipped-or-failed-formulae`

: Use these skipped or failed formulae from formulae steps for a formulae
  dependents step.

`--tested-formulae`

: Use these tested formulae from formulae steps for a formulae dependents step.

### `tests` \[*`options`*\]

Run Homebrew's unit and integration tests. This also runs most of the tests for
other operating systems by simulating them.

`--coverage`

: Generate code coverage reports.

`--generic`

: Run only OS-agnostic tests.

`--online`

: Include tests that use the GitHub API and tests that use any of the taps for
  official external commands.

`--debug`

: Enable debugging using `ruby/debug`, or surface the standard `odebug` output.

`--changed`

: Only runs tests on files that were changed from the `main` branch.

`--fail-fast`

: Exit early on the first failing test.

`--load-only`

: Load each test file independently without running its examples.

`--no-parallel`

: Run tests serially.

`--stackprof`

: Use `stackprof` to profile tests.

`--vernier`

: Use `vernier` to profile tests.

`--ruby-prof`

: Use `ruby-prof` to profile tests.

`--only`

: Run only `<test_script>_spec.rb`. Appending `:<line_number>` will start at a
  specific line.

`--shard`

: Run only `<index>` of `<total>` test shards.

`--profile`

: Output the *`n`* slowest tests. When run without `--no-parallel` this will
  output the slowest tests for each parallel test process.

`--seed`

: Randomise tests with the specified *`value`* instead of a random seed.

### `typecheck`, `tc` \[*`options`*\] \[*`tap`* ...\]

Check for typechecking errors using Sorbet.

`--fix`

: Automatically fix type errors.

`-q`, `--quiet`

: Silence all non-critical errors.

`--update`

: Update RBI files.

`--update-all`

: Update all RBI files rather than just updated gems.

`--suggest-typed`

: Try upgrading `typed` sigils.

`--lsp`

: Start the Sorbet LSP server.

`--dir`

: Typecheck all files in a specific directory.

`--file`

: Typecheck a single file.

`--ignore`

: Ignores input files that contain the given string in their paths (relative to
  the input path passed to Sorbet).

### `unbottled` \[*`options`*\] \[*`formula`* ...\]

Show the unbottled dependents of formulae.

`--tag`

: Use the specified bottle tag (e.g. `big_sur`) instead of the current OS.

`--dependents`

: Skip getting analytics data and sort by number of dependents instead.

`--total`

: Print the number of unbottled and total formulae.

`--lost`

: Print the `homebrew/core` commits where bottles were lost in the last week.

### `unpack` \[*`options`*\] *`formula`*\|*`cask`* \[...\]

Unpack the files for the *`formula`* or *`cask`* into subdirectories of the
current working directory.

`--destdir`

: Create subdirectories in the directory named by *`path`* instead.

`--patch`

: Patches for *`formula`* will be applied to the unpacked source.

`-g`, `--git`

: Initialise a Git repository in the unpacked source. This is useful for
  creating patches for the software.

`-f`, `--force`

: Overwrite the destination directory if it already exists.

`--formula`

: Treat all named arguments as formulae.

`--cask`

: Treat all named arguments as casks.

### `update-perl-resources` \[`--print-only`\] \[`--ignore-errors`\] *`formula`* \[...\]

Update versions for CPAN resource blocks in *`formula`*.

`-p`, `--print-only`

: Print the updated resource blocks instead of changing *`formula`*.

`--ignore-errors`

: Continue processing even if some resources can't be resolved.

### `update-python-resources` \[*`options`*\] *`formula`* \[...\]

Update versions for PyPI resource blocks in *`formula`*.

`-p`, `--print-only`

: Print the updated resource blocks instead of changing *`formula`*.

`--ignore-errors`

: Record all discovered resources, even those that can't be resolved
  successfully. This option is ignored for homebrew/core formulae.

`--ignore-non-pypi-packages`

: Don't fail if *`formula`* is not a PyPI package.

`--ignore-main-package-cooldown`

: Bypass the release cooldown for *`formula`*'s own package when resolving
  resources. Its dependencies still respect the cooldown. This option is ignored
  for official taps.

`--install-dependencies`

: Install missing dependencies required to update resources.

`--version`

: Use the specified *`version`* when finding resources for *`formula`*. If no
  version is specified, the current version for *`formula`* will be used.

`--package-name`

: Use the specified *`package-name`* when finding resources for *`formula`*. If
  no package name is specified, it will be inferred from the formula's stable
  URL.

`--extra-packages`

: Include these additional packages when finding resources.

`--exclude-packages`

: Exclude these packages when finding resources.

### `update-test` \[*`options`*\]

Run a test of `brew update` with a new repository clone. If no options are
passed, use `origin/main` as the start commit.

`--to-tag`

: Set `$HOMEBREW_UPDATE_TO_TAG` to test updating between tags.

`--keep-tmp`

: Retain the temporary directory containing the new repository clone.

`--commit`

: Use the specified *`commit`* as the start commit.

`--before`

: Use the commit at the specified *`date`* as the start commit.

### `vendor-gems` \[`--update=`\] \[`--no-commit`\]

Install and commit Homebrew's vendored gems.

`--update`

: Update the specified list of vendored gems to the latest version.

`--no-commit`

: Do not generate a new commit upon completion.

### `verify` \[*`options`*\] \[*`formula`* ...\]

Verify the build provenance of bottles against the Sigstore attestations
published with them. This fetches each bottle's manifest, which holds its
attestation, and verifies it for the bottle's checksum in the formula. It does
not download the bottles: `brew fetch` checks one against that checksum. A
bottle that has no attestation is only warned about if it is from a tap that
does not attest its bottles or for a system that Homebrew no longer builds
bottles for.

`--os`

: Verify bottles for the given operating system. (Pass `all` to verify for all
  operating systems.)

`--arch`

: Verify bottles for the given CPU architecture. (Pass `all` to verify for all
  architectures.)

`--bottle-tag`

: Verify the bottle for the given tag.

`--tap`

: Verify every bottle of every formula in *`tap`* that is not disabled and
  report how many have a valid attestation. For `homebrew/core`, also check that
  the JSON API names the bottle and the manifest of each that the tap and the
  registry do, which needs the tap at the revision the API was generated from.

`--deps`

: Also verify the bottles of dependencies of any listed *`formula`*.

`-f`, `--force`

: Remove previously cached manifests and re-fetch them.

`-j`, `--json`

: Return JSON for the attestation data for each bottle or, with `--tap`, for the
  report.

### `which-update` \[*`options`*\] *`database`*

Database update for `brew which-formula`.

`--bottle-json-dir`

: Use generated bottle JSON files in the given directory to update formula
  entries.

`--removed-formulae-file`

: Remove database entries for formulae listed in the given file.

`--pull-request`

: Update entries for formula changes in the given pull request number.

`--repository`

: GitHub repository for `--pull-request` (default: `$GITHUB_REPOSITORY`).

`--summary-file`

: Output a summary of the changes to a file.

## GLOBAL CASK OPTIONS

These options are applicable to the `install`, `reinstall` and `upgrade`
subcommands with the `--cask` switch.

`--appdir`

: Target location for Applications (default: `/Applications`).

`--appimagedir`

: Target location for AppImages (default: `~/Applications`).

`--keyboard-layoutdir`

: Target location for Keyboard Layouts (default: `/Library/Keyboard Layouts`).

`--colorpickerdir`

: Target location for Color Pickers (default: `~/Library/ColorPickers`).

`--prefpanedir`

: Target location for Preference Panes (default: `~/Library/PreferencePanes`).

`--qlplugindir`

: Target location for Quick Look Plugins (default: `~/Library/QuickLook`).

`--mdimporterdir`

: Target location for Spotlight Plugins (default: `~/Library/Spotlight`).

`--dictionarydir`

: Target location for Dictionaries (default: `~/Library/Dictionaries`).

`--fontdir`

: Target location for Fonts (default: `~/Library/Fonts`).

`--servicedir`

: Target location for Services (default: `~/Library/Services`).

`--input-methoddir`

: Target location for Input Methods (default: `~/Library/Input Methods`).

`--internet-plugindir`

: Target location for Internet Plugins (default: `~/Library/Internet Plug-Ins`).

`--audio-unit-plugindir`

: Target location for Audio Unit Plugins (default:
  `~/Library/Audio/Plug-Ins/Components`).

`--vst-plugindir`

: Target location for VST Plugins (default: `~/Library/Audio/Plug-Ins/VST`).

`--vst3-plugindir`

: Target location for VST3 Plugins (default: `~/Library/Audio/Plug-Ins/VST3`).

`--screen-saverdir`

: Target location for Screen Savers (default: `~/Library/Screen Savers`).

`--language`

: Comma-separated list of language codes to prefer for cask installation. The
  first matching language is used, otherwise it reverts to the cask's default
  language. The default value is the language of your system.

## GLOBAL OPTIONS

These options are applicable across multiple subcommands.

`-d`, `--debug`

: Display any debugging information.

`-q`, `--quiet`

: Make some output more quiet.

`-v`, `--verbose`

: Make some output more verbose.

`-h`, `--help`

: Show this message.

## CUSTOM EXTERNAL COMMANDS

Homebrew, like `git`(1), supports external commands. These are executable
scripts that reside somewhere in the `$PATH`, named `brew-`*`cmdname`* or
`brew-`*`cmdname`*`.rb`, which can be invoked like `brew` *`cmdname`*. This
allows you to create your own commands without modifying Homebrew's internals.

Instructions for creating your own commands can be found in the docs:
<https://docs.brew.sh/External-Commands>

## SPECIFYING FORMULAE

Many Homebrew commands accept one or more *`formula`* arguments. These arguments
can take several different forms:

* The name of a formula: e.g. `git`, `node`, `wget`.

* The fully-qualified name of a tapped formula: Sometimes a formula from a
  tapped repository may conflict with one in `homebrew/core`. You can still
  access these formulae by using a special syntax, e.g. `homebrew/dupes/vim` or
  `homebrew/versions/node4`.

## SPECIFYING CASKS

Many commands that work with casks accept one or more *`cask`* arguments. These
can be specified the same way as the *`formula`* arguments described in
`SPECIFYING FORMULAE` above.

## ENVIRONMENT

Note that environment variables must have a value set to be detected. For
example, run `export HOMEBREW_NO_INSECURE_REDIRECT=1` rather than just `export
HOMEBREW_NO_INSECURE_REDIRECT`.

`HOMEBREW_*` environment variables can also be set in Homebrew's environment
files:

* `/etc/homebrew/brew.env` (system-wide)

* `${HOMEBREW_PREFIX}/etc/homebrew/brew.env` (prefix-specific)

* `$XDG_CONFIG_HOME/homebrew/brew.env` if `$XDG_CONFIG_HOME` is set or
  `~/.homebrew/brew.env` otherwise (user-specific)

By default, Homebrew reads these files in the order shown. Each setting
overrides the value from your shell or an earlier file. To clear an inherited
setting, leave its value empty in your `brew.env` (e.g.
`HOMEBREW_NO_AUTO_UPDATE=`). Run `brew config` to check which non-default
settings are in effect.

Note that these files do not support shell variable expansion (e.g. `$HOME`) or
command execution (e.g. `$(cat file)`).

For MDM configuration, package restrictions and policy ownership, see:

[Homebrew for Mac Admins][1]

[Homebrew Package Policies][2]

`HOMEBREW_API_AUTO_UPDATE_SECS`

: Check Homebrew's API for new formulae or cask data every
  `$HOMEBREW_API_AUTO_UPDATE_SECS` seconds. Alternatively, disable API
  auto-update checks entirely with `$HOMEBREW_NO_AUTO_UPDATE`.
  
  *Default:* `450`.

`HOMEBREW_API_DOMAIN`

: Use this URL as the download mirror for Homebrew JSON API. If metadata files
  at that URL are temporarily unavailable, the default API domain will be used
  as a fallback mirror.
  
  *Default:* `https://formulae.brew.sh/api`.

`HOMEBREW_ARTIFACT_DOMAIN`

: Prefix all download URLs, including those for bottles, with this value. For
  example, `export HOMEBREW_ARTIFACT_DOMAIN=http://localhost:8080` will cause a
  formula with the URL `https://example.com/foo.tar.gz` to instead download from
  `http://localhost:8080/https://example.com/foo.tar.gz`. Bottle URLs however,
  have their domain replaced with this prefix. This results in e.g.
  `https://ghcr.io/v2/homebrew/core/gettext/manifests/0.21` to instead be
  downloaded from
  `http://localhost:8080/v2/homebrew/core/gettext/manifests/0.21`. If the value
  already contains a `/v2` path (e.g. an OCI registry proxying GitHub Packages
  under a repository prefix such as `https://mirror.example.com/v2/ghcr-io`),
  the `v2` path is not duplicated, resulting in e.g.
  `https://mirror.example.com/v2/ghcr-io/homebrew/core/gettext/manifests/0.21`.

`HOMEBREW_ARTIFACT_DOMAIN_NO_FALLBACK`

: When `$HOMEBREW_ARTIFACT_DOMAIN` and `$HOMEBREW_ARTIFACT_DOMAIN_NO_FALLBACK`
  are both set, if the request to `$HOMEBREW_ARTIFACT_DOMAIN` fails then
  Homebrew will error rather than trying any other/default URLs.

`HOMEBREW_AUTO_UPDATE_QUIET`

: If set, the auto-update run before commands like `brew install`, `brew
  upgrade` or `brew tap` will not show information about new, outdated or
  deleted formulae and casks.

`HOMEBREW_AUTO_UPDATE_SECS`

: Run `brew update` once every `$HOMEBREW_AUTO_UPDATE_SECS` seconds before some
  commands, e.g. `brew install`, `brew upgrade` or `brew tap`. Alternatively,
  disable auto-update entirely with `$HOMEBREW_NO_AUTO_UPDATE`.
  
  *Default:* `86400` (24 hours), `3600` (1 hour) if a developer command has been
  run or `300` (5 minutes) if `$HOMEBREW_NO_INSTALL_FROM_API` is set.

`HOMEBREW_AVOID_NESTED_SANDBOXING`

: If set, skip Homebrew's sandbox when it is itself running inside another
  sandbox, for an unprivileged user outside the default prefix. This trades
  Homebrew's build-time network and filesystem denial for trust in the outer
  sandbox. Homebrew errors out if the prefix or group makes skipping
  unsupported.

`HOMEBREW_BAT`

: If set, use `bat` for the `brew cat` command. Set `$BAT_CONFIG_PATH` to use a
  custom configuration file and `$BAT_THEME` to select a theme.

`HOMEBREW_BOTTLE_DOMAIN`

: Use this URL as the download mirror for bottles and their manifests. If a
  bottle or manifest is unavailable at the mirror, the default bottle domain
  will be used as a fallback. Prefer `$HOMEBREW_ARTIFACT_DOMAIN` for a mirror
  that transparently proxies all Homebrew downloads. For example, `export
  HOMEBREW_BOTTLE_DOMAIN=http://localhost:8080` will cause all bottles to
  download from the prefix `http://localhost:8080/`.
  
  *Default:* `https://ghcr.io/v2/homebrew/core`.

`HOMEBREW_BREW_GIT_REMOTE`

: Use this URL as the Homebrew/brew `git`(1) remote.
  
  *Default:* `https://github.com/Homebrew/brew`.

`HOMEBREW_BROWSER`

: Use this as the browser when opening project homepages.
  
  *Default:* `$BROWSER` or the OS's default browser.

`HOMEBREW_BUNDLE_CLEANUP_NO_BREW`

: If set, `brew bundle cleanup` will not clean up formula dependencies.

`HOMEBREW_BUNDLE_CLEANUP_NO_CARGO`

: If set, `brew bundle cleanup` will not clean up Cargo packages.

`HOMEBREW_BUNDLE_CLEANUP_NO_CASK`

: If set, `brew bundle cleanup` will not clean up cask dependencies.

`HOMEBREW_BUNDLE_CLEANUP_NO_FLATPAK`

: If set, `brew bundle cleanup` will not clean up Flatpak packages.

`HOMEBREW_BUNDLE_CLEANUP_NO_GO`

: If set, `brew bundle cleanup` will not clean up Go packages.

`HOMEBREW_BUNDLE_CLEANUP_NO_KREW`

: If set, `brew bundle cleanup` will not clean up Krew plugins.

`HOMEBREW_BUNDLE_CLEANUP_NO_MAS`

: If set, `brew bundle cleanup` will not clean up Mac App Store dependencies.

`HOMEBREW_BUNDLE_CLEANUP_NO_NPM`

: If set, `brew bundle cleanup` will not clean up npm packages.

`HOMEBREW_BUNDLE_CLEANUP_NO_TAP`

: If set, `brew bundle cleanup` will not clean up tap dependencies.

`HOMEBREW_BUNDLE_CLEANUP_NO_UV`

: If set, `brew bundle cleanup` will not clean up uv tools.

`HOMEBREW_BUNDLE_CLEANUP_NO_VSCODE`

: If set, `brew bundle cleanup` will not clean up VSCode (and forks/variants)
  extensions.

`HOMEBREW_BUNDLE_CLEANUP_NO_WINGET`

: If set, `brew bundle cleanup` will not clean up WinGet packages.

`HOMEBREW_BUNDLE_DUMP_ADOPTABLE`

: If set, enable `brew bundle dump --adoptable` by default.

`HOMEBREW_BUNDLE_DUMP_NO_BREW`

: If set, `brew bundle dump` will not dump formula dependencies.

`HOMEBREW_BUNDLE_DUMP_NO_CARGO`

: If set, `brew bundle dump` will not dump Cargo packages.

`HOMEBREW_BUNDLE_DUMP_NO_CASK`

: If set, `brew bundle dump` will not dump cask dependencies.

`HOMEBREW_BUNDLE_DUMP_NO_FLATPAK`

: If set, `brew bundle dump` will not dump Flatpak packages.

`HOMEBREW_BUNDLE_DUMP_NO_GO`

: If set, `brew bundle dump` will not dump Go packages.

`HOMEBREW_BUNDLE_DUMP_NO_KREW`

: If set, `brew bundle dump` will not dump Krew plugins.

`HOMEBREW_BUNDLE_DUMP_NO_MAS`

: If set, `brew bundle dump` will not dump Mac App Store dependencies.

`HOMEBREW_BUNDLE_DUMP_NO_NPM`

: If set, `brew bundle dump` will not dump npm packages.

`HOMEBREW_BUNDLE_DUMP_NO_TAP`

: If set, `brew bundle dump` will not dump tap dependencies.

`HOMEBREW_BUNDLE_DUMP_NO_UV`

: If set, `brew bundle dump` will not dump uv tools.

`HOMEBREW_BUNDLE_DUMP_NO_VSCODE`

: If set, `brew bundle dump` will not dump VSCode (and forks/variants)
  extensions.

`HOMEBREW_BUNDLE_DUMP_NO_WINGET`

: If set, `brew bundle dump` will not dump WinGet packages.

`HOMEBREW_BUNDLE_NO_DESCRIBE`

: If set, do not enable bundle description comments from
  `$HOMEBREW_BUNDLE_DESCRIBE` or the default. This does not disable an explicit
  `--describe`.

`HOMEBREW_BUNDLE_SECRETS`

: If set, do not enable the default secret scrubbing. This does not disable an
  explicit `--no-secrets`.

`HOMEBREW_BUNDLE_USER_CACHE`

: If set, use this directory as the `bundle`(1) user cache.

`HOMEBREW_CACHE`

: Use this directory as the download cache.
  
  *Default:* macOS: `~/Library/Caches/Homebrew`, Linux:
  `$XDG_CACHE_HOME/Homebrew` or `~/.cache/Homebrew`.

`HOMEBREW_CASK_OPTS`

: Append these options to all `cask` commands. All `--*dir` options,
  `--language`, `--require-sha` and `--no-binaries` are supported. For example,
  you might add something like the following to your `~/.profile`,
  `~/.bash_profile`, or `~/.zshenv`:
  
  `export HOMEBREW_CASK_OPTS="--appdir=${HOME}/Applications
  --fontdir=/Library/Fonts"`

`HOMEBREW_CLEANUP_MAX_AGE_DAYS`

: Cleanup all cached files older than this many days.
  
  *Default:* `120`.

`HOMEBREW_CLEANUP_PERIODIC_FULL_DAYS`

: If set, `brew install`, `brew upgrade` and `brew reinstall` will cleanup all
  formulae when this number of days has passed.
  
  *Default:* `30`.

`HOMEBREW_COLOR`

: If set, force colour output on non-TTY outputs.

`HOMEBREW_CORE_GIT_REMOTE`

: Use this URL as the Homebrew/homebrew-core `git`(1) remote.
  
  *Default:* `https://github.com/Homebrew/homebrew-core`.

`HOMEBREW_CURLRC`

: If set to an absolute path (i.e. beginning with `/`), pass it with `--config`
  when invoking `curl`(1). If set but *not* a valid path, do not pass
  `--disable`, which disables the use of `.curlrc`. Git operations, including
  repository fetches in `brew update`, do not use this file because Git uses its
  own transport and configuration.

`HOMEBREW_CURL_PATH`

: Suggest a `curl` executable for Homebrew to use. Homebrew may prefer another
  executable for security or reliability.

`HOMEBREW_CURL_RETRIES`

: Pass the given retry count to `--retry` when invoking `curl`(1).
  
  *Default:* `3`.

`HOMEBREW_CURL_VERBOSE`

: If set, pass `--verbose` when invoking `curl`(1).

`HOMEBREW_DEBUG`

: If set, always assume `--debug` when running commands.

`HOMEBREW_DEVELOPER`

: If set, tweak behaviour to be more relevant for Homebrew developers (active or
  budding) by e.g. turning warnings into errors.

`HOMEBREW_DISABLE_DEBREW`

: If set, the interactive formula debugger available via `--debug` will be
  disabled.

`HOMEBREW_DISABLE_LOAD_FORMULA`

: If set, refuse to load formulae. This is useful when formulae are not trusted
  (such as in pull requests).

`HOMEBREW_DISPLAY`

: Use this X11 display when opening a page in a browser, for example with `brew
  home`. Primarily useful on Linux.
  
  *Default:* `$DISPLAY`.

`HOMEBREW_DISPLAY_INSTALL_TIMES`

: If set, print install times for each formula at the end of the run.

`HOMEBREW_DOCKER_REGISTRY_BASIC_AUTH_TOKEN`

: Use this base64 encoded username and password for authenticating with a Docker
  registry proxying GitHub Packages. If set to `none`, no authentication header
  will be sent. This can be used, if remote `$HOMEBREW_ARTIFACT_DOMAIN` does not
  support any authentication. If `$HOMEBREW_DOCKER_REGISTRY_TOKEN` is set, it
  will be used instead.

`HOMEBREW_DOCKER_REGISTRY_TOKEN`

: Use this bearer token for authenticating with a Docker registry proxying
  GitHub Packages. Preferred over `$HOMEBREW_DOCKER_REGISTRY_BASIC_AUTH_TOKEN`.

`HOMEBREW_DOWNLOAD_CONCURRENCY`

: Use this many concurrent connections for downloads. The default, `auto`, uses
  twice the number of available CPU cores, which gave the best performance in
  Homebrew's benchmarks. Set to `1` to download one file at a time.
  
  *Default:* `auto`.

`HOMEBREW_EDITOR`

: Choose an editor for `brew edit`. To edit Homebrew itself, use an editor that
  can open a project directory.
  
  *Default:* `$EDITOR` or `$VISUAL`.

`HOMEBREW_ENV_SYNC_STRICT`

: If set, `brew *env-sync` will only sync the exact installed versions of
  formulae.

`HOMEBREW_FAIL_LOG_LINES`

: Output this many lines of output on formula `system` failures.
  
  *Default:* `15`.

`HOMEBREW_FORBIDDEN_CASKS`

: A space-separated list of casks. Homebrew will refuse to install a cask if it
  or any of its dependencies is on this list.

`HOMEBREW_FORBIDDEN_FORMULAE`

: A space-separated list of formulae. Homebrew will refuse to install a formula
  or cask if it or any of its dependencies is on this list.

`HOMEBREW_FORBIDDEN_LICENSES`

: A space-separated list of SPDX licence identifiers. Homebrew will refuse to
  install a formula if it or any of its dependencies has a licence on this list.

`HOMEBREW_FORBIDDEN_OWNER`

: The person who has set any `$HOMEBREW_FORBIDDEN_*` variables.
  
  *Default:* `you`.

`HOMEBREW_FORBIDDEN_OWNER_CONTACT`

: How to contact the `$HOMEBREW_FORBIDDEN_OWNER`, if set and necessary.

`HOMEBREW_FORBIDDEN_TAPS`

: A space-separated list of taps. Homebrew will refuse to install a formula if
  it or any of its dependencies is in a tap on this list. Each entry is a
  `user/repository` name (which matches only taps using the default GitHub
  remote) or a remote URL (required to match taps with a custom remote).

`HOMEBREW_FORBID_PACKAGES_FROM_PATHS`

: No-op. Loading formulae and casks from paths is always disabled.
  
  *Default:* `true`.

`HOMEBREW_FORCE_API_AUTO_UPDATE`

: If set, update the Homebrew API formula or cask data even if
  `$HOMEBREW_NO_AUTO_UPDATE` is set.

`HOMEBREW_FORCE_BREWED_CA_CERTIFICATES`

: If set, always use a Homebrew-installed `ca-certificates` rather than the
  system version.

`HOMEBREW_FORCE_BREWED_CURL`

: If set, prefer a Homebrew-installed `curl`(1), installing it if needed.
  Automatically set if no suitable `curl` is available.

`HOMEBREW_FORCE_BREWED_GIT`

: If set, prefer a Homebrew-installed `git`(1), installing it if needed.
  Automatically set if no suitable `git` is available.

`HOMEBREW_FORCE_VENDOR_RUBY`

: If set, always use Homebrew's vendored, relocatable Ruby version even if the
  system version of Ruby is new enough.

`HOMEBREW_FORMULA_BUILD_NETWORK`

: If set, controls network access to the sandbox for formulae builds. Overrides
  any controls set through DSL usage inside formulae. Must be `allow` or `deny`.
  If no value is set through this environment variable or DSL usage, the default
  behaviour is `allow`.

`HOMEBREW_FORMULA_POSTINSTALL_NETWORK`

: If set, controls network access to the sandbox for formulae postinstall.
  Overrides any controls set through DSL usage inside formulae. Must be `allow`
  or `deny`. If no value is set through this environment variable or DSL usage,
  the default behaviour is `allow`.

`HOMEBREW_FORMULA_TEST_NETWORK`

: If set, controls network access to the sandbox for formulae test. Overrides
  any controls set through DSL usage inside formulae. Must be `allow` or `deny`.
  If no value is set through this environment variable or DSL usage, the default
  behaviour is `allow`.

`HOMEBREW_GITHUB_API_TOKEN`

: Use this personal access token for the GitHub API, for features such as `brew
  search`. You can create one at <https://github.com/settings/tokens>. If set,
  GitHub will allow you a greater number of API requests. For more information,
  see: <https://docs.github.com/en/rest/overview/rate-limits-for-the-rest-api>
  
  *Note:* Homebrew doesn't require permissions for any of the scopes, but some
  developer commands may require additional permissions.

`HOMEBREW_GITHUB_PACKAGES_TOKEN`

: Use this GitHub personal access token when accessing the GitHub Packages
  Registry (where bottles may be stored).

`HOMEBREW_GITHUB_PACKAGES_USER`

: Use this username when accessing the GitHub Packages Registry (where bottles
  may be stored).

`HOMEBREW_GIT_COMMITTER_EMAIL`

: Set the Git committer email to this value.

`HOMEBREW_GIT_COMMITTER_NAME`

: Set the Git committer name to this value.

`HOMEBREW_GIT_EMAIL`

: Set the Git author name and, if `$HOMEBREW_GIT_COMMITTER_EMAIL` is unset,
  committer email to this value.

`HOMEBREW_GIT_NAME`

: Set the Git author name and, if `$HOMEBREW_GIT_COMMITTER_NAME` is unset,
  committer name to this value.

`HOMEBREW_GIT_PATH`

: Suggest a `git` executable for Homebrew to use. Homebrew may prefer another
  executable for security or reliability.

`HOMEBREW_INSTALL_BADGE`

: Print this text before the installation summary of each successful build.
  
  *Default:* The "Beer Mug" emoji.

`HOMEBREW_LIVECHECK_AUTOBUMP`

: If set, `brew livecheck` will include data for packages that are autobumped by
  BrewTestBot.

`HOMEBREW_LIVECHECK_WATCHLIST`

: Consult this file for the list of formulae to check by default when no formula
  argument is passed to `brew livecheck`.
  
  *Default:* `${XDG_CONFIG_HOME}/homebrew/livecheck_watchlist.txt` if
  `$XDG_CONFIG_HOME` is set or `~/.homebrew/livecheck_watchlist.txt` otherwise.

`HOMEBREW_LOCK_CONTEXT`

: If set, Homebrew will add this output as additional context for locking
  errors. This is useful when running `brew` in the background.

`HOMEBREW_LOGS`

: Use this directory to store log files.
  
  *Default:* macOS: `~/Library/Logs/Homebrew`, Linux:
  `${XDG_CACHE_HOME}/Homebrew/Logs` or `~/.cache/Homebrew/Logs`.

`HOMEBREW_MAKE_JOBS`

: Use this value as the number of parallel jobs to run when building with
  `make`(1).
  
  *Default:* The number of available CPU cores.

`HOMEBREW_NO_ANALYTICS`

: If set, do not send analytics. For more information, see:
  <https://docs.brew.sh/Analytics>

`HOMEBREW_NO_ASK`

: If set, skip the default confirmation prompts for `install`, `reinstall` and
  `upgrade`.

`HOMEBREW_NO_AUTOREMOVE`

: If set, calls to `brew cleanup` and `brew uninstall` will not automatically
  remove unused formula dependents.

`HOMEBREW_NO_AUTO_UPDATE`

: If set, do not automatically update before running some commands, e.g. `brew
  install`, `brew upgrade` or `brew tap`. Preferably, run this less often by
  setting `$HOMEBREW_AUTO_UPDATE_SECS` to a value higher than the default. Note
  that setting this and e.g. tapping new taps may result in a broken
  configuration. Please ensure you always run `brew update` before reporting any
  issues.

`HOMEBREW_NO_BOOTSNAP`

: If set, do not use Bootsnap to speed up repeated `brew` calls.

`HOMEBREW_NO_CLEANUP_FORMULAE`

: A comma-separated list of formulae. Homebrew will refuse to clean up or
  autoremove a formula if it appears on this list.

`HOMEBREW_NO_COLOR`

: If set, do not print text with colour added.
  
  *Default:* `$NO_COLOR`.

`HOMEBREW_NO_EMOJI`

: If set, do not print `$HOMEBREW_INSTALL_BADGE` on a successful build.

`HOMEBREW_NO_ENV_HINTS`

: If set, do not print any hints about changing Homebrew's behaviour with
  environment variables.

`HOMEBREW_NO_GITHUB_API`

: If set, do not use the GitHub API, e.g. for searches or fetching relevant
  issues after a failed install.

`HOMEBREW_NO_INSECURE_REDIRECT`

: If set, forbid redirects from secure HTTPS to insecure HTTP.
  
  *Note:* while ensuring your downloads are fully secure, this is likely to
  cause sources for certain formulae hosted by SourceForge, GNU or GNOME to fail
  to download.

`HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK`

: If set, do not check for broken linkage of dependents or outdated dependents
  after installing, upgrading or reinstalling formulae. This will result in
  fewer dependents (and their dependencies) being upgraded or reinstalled but
  may result in more breakage from running `brew install` *`formula`* or `brew
  upgrade` *`formula`*.

`HOMEBREW_NO_INSTALL_CLEANUP`

: If set, `brew install`, `brew upgrade` and `brew reinstall` will never
  automatically cleanup installed/upgraded/reinstalled formulae or all formulae
  every `$HOMEBREW_CLEANUP_PERIODIC_FULL_DAYS` days. Alternatively,
  `$HOMEBREW_NO_CLEANUP_FORMULAE` allows specifying specific formulae to not
  clean up.

`HOMEBREW_NO_INSTALL_FROM_API`

: If set, do not install formulae and casks in homebrew/core and homebrew/cask
  taps using Homebrew's API and instead use (large, slow) local checkouts of
  these repositories.

`HOMEBREW_NO_INSTALL_UPGRADE`

: If set, `brew install` *`formula|cask`* will not upgrade *`formula|cask`* if
  it is installed but outdated.

`HOMEBREW_NO_PATH_SHADOW_CHECK`

: If set, `brew info`, `brew install` and `brew pin` will not warn when a
  formula's executables are shadowed by other commands earlier on `$PATH`.

`HOMEBREW_NO_RELOCATE_BUILD_PREFIX`

: If set, do not relocate bottles built for a different prefix at install time.
  Homebrew will build from source instead.

`HOMEBREW_NO_SUDO`

: If set, do not run commands with `sudo`(8). Automatically enabled when `sudo`
  is missing, reports a recognised inability to elevate privileges or explicitly
  denies access. A password requirement or an inconclusive check preserves
  normal `sudo` behaviour.

`HOMEBREW_NO_UPDATE_REPORT_NEW`

: If set, `brew update` will not show the list of newly added formulae/casks.

`HOMEBREW_NO_UPGRADE_AUTO_UPDATES_CASKS`

: If set, `brew upgrade` will not automatically upgrade casks with `auto_updates
  true`. Does not affect `--greedy` or `--greedy-auto-updates` upgrades.

`HOMEBREW_NO_UPGRADE_QUIT_CASKS`

: If set, `brew upgrade` will not quit running applications for casks during
  upgrades.

`HOMEBREW_NO_VERIFY_ATTESTATIONS`

: If set, Homebrew will not verify cryptographic attestations of build
  provenance for bottles.

`HOMEBREW_PIP_INDEX_URL`

: If set, `brew install` *`formula`* will use this URL to download PyPI package
  resources.
  
  *Default:* `https://pypi.org/simple`.

`HOMEBREW_RELEASE_COOLDOWN_NOW`

: If set to an ISO 8601 time, delay npm and PyPI packages published within the
  day before it rather than before the current time, so every build in a CI run
  resolves the same dependency versions. Times without an offset are UTC. Times
  in the future use the current time, so the delay is never shorter.

`HOMEBREW_SIMULATE_MACOS_ON_LINUX`

: If set, running Homebrew on Linux will simulate certain macOS code paths. This
  is useful when auditing macOS formulae while on Linux.

`HOMEBREW_SKIP_OR_LATER_BOTTLES`

: If set along with `$HOMEBREW_DEVELOPER`, do not use bottles from older
  versions of macOS. This is useful in development on new macOS versions.

`HOMEBREW_SORBET_RECURSIVE`

: If set along with `$HOMEBREW_SORBET_RUNTIME`, enable recursive typechecking
  using Sorbet. Automatically enabled when running `brew tests`.

`HOMEBREW_SORBET_RUNTIME`

: If set, enable runtime typechecking using Sorbet. Set by default when running
  `brew test`, `brew test-bot` or `brew tests`.

`HOMEBREW_SSH_CONFIG_PATH`

: If set, Homebrew will use the given config file instead of `~/.ssh/config`
  when fetching Git repositories over SSH.
  
  *Default:* `~/.ssh/config`

`HOMEBREW_SUDO_THROUGH_SUDO_USER`

: If set, Homebrew will use the `$SUDO_USER` environment variable to define the
  user to `sudo`(8) through when running `sudo`(8).

`HOMEBREW_SVN`

: Suggest an `svn`(1) executable for Homebrew to use. Homebrew may prefer
  another executable for security or reliability.

`HOMEBREW_TEMP`

: Use this path as the temporary directory for building packages. Changing this
  may be needed if your system temporary directory and Homebrew prefix are on
  different volumes, as macOS has trouble moving symlinks across volumes when
  the target does not yet exist. This issue typically occurs when using
  FileVault or custom SSD configurations.
  
  *Default:* macOS: `/private/tmp`, Linux: `/var/tmp`.

`HOMEBREW_UPDATE_TO_TAG`

: If set, always use the latest stable tag (even if developer commands have been
  run).

`HOMEBREW_UPGRADE_GREEDY`

: If set, pass `--greedy` to all cask upgrade commands.

`HOMEBREW_UPGRADE_GREEDY_CASKS`

: A space-separated list of casks. Homebrew will act as if `--greedy` was passed
  when upgrading any cask on this list.

`HOMEBREW_VERBOSE`

: If set, always assume `--verbose` when running commands.

`HOMEBREW_VERBOSE_USING_DOTS`

: If set, verbose output will print a `.` no more than once a minute. This can
  be useful to avoid long-running Homebrew commands being killed due to no
  output.

`SUDO_ASKPASS`

: If set, pass the `-A` option when calling `sudo`(8).

`all_proxy`

: Use this SOCKS5 proxy for `curl`(1), `git`(1) and `svn`(1) when downloading
  through Homebrew.

`ftp_proxy`

: Use this FTP proxy for `curl`(1), `git`(1) and `svn`(1) when downloading
  through Homebrew.

`http_proxy`

: Use this HTTP proxy for `curl`(1), `git`(1) and `svn`(1) when downloading
  through Homebrew.

`https_proxy`

: Use this HTTPS proxy for `curl`(1), `git`(1) and `svn`(1) when downloading
  through Homebrew.

`no_proxy`

: A comma-separated list of hostnames and domain names excluded from proxying by
  `curl`(1), `git`(1) and `svn`(1) when downloading through Homebrew.

## USING HOMEBREW BEHIND A PROXY

Set the `http_proxy`, `https_proxy`, `all_proxy`, `ftp_proxy` and/or `no_proxy`
environment variables documented above.

For example, to use an unauthenticated HTTP or SOCKS5 proxy:

    export http_proxy=http://$HOST:$PORT
    
    export all_proxy=socks5://$HOST:$PORT

And for an authenticated HTTP proxy:

    export http_proxy=http://$USER:$PASSWORD@$HOST:$PORT

## SEE ALSO

Homebrew Documentation: <https://docs.brew.sh>

Homebrew API: <https://docs.brew.sh/rubydoc/>

[Homebrew for teams at work][3]

`git`(1), `git-log`(1)

## AUTHORS

Homebrew's Project Leader is Mike McQuaid.

Homebrew's Lead Maintainers are Bevan Kay, Carlo Cabrera, Justin Krehel, Michael
Cho, Mike McQuaid, Nanda H Krishna, Patrick Linnane, Rui Chen, Ruoyu Zhong, Sam
Ford and Sean Molenaar.

Homebrew's Security Team members are Andrew Nesbitt, Mike McQuaid, Patrick
Linnane and William Woodruff.

Homebrew's other Maintainers are Andrew Nesbitt, Anton Melnikov, Bo Anderson,
Branch Vincent, Caleb Xu, Daeho Ro, Douglas Eichelberger, Dustin Rodrigues, FX
Coudert, Harald Nordgren, Issy Long, Klaus Hipp, Markus Reiter, Michka Popoff,
Štefan Baebler, Thierry Moisan, William Woodruff and hyuraku.

## BUGS

See Homebrew's issue trackers on GitHub:

**Homebrew/brew**

: <https://github.com/Homebrew/brew/issues>

**Homebrew/homebrew-core**

: <https://github.com/Homebrew/homebrew-core/issues>

**Homebrew/homebrew-cask**

: <https://github.com/Homebrew/homebrew-cask/issues>



[1]: https://docs.brew.sh/Homebrew-for-Mac-Admins
[2]: https://docs.brew.sh/Homebrew-Package-Policies
[3]: https://docs.brew.sh/Homebrew-for-Teams
