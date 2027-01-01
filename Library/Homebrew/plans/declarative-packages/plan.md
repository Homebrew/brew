# Declarative packages and isolated Ruby execution

## Goal

Let Homebrew read any formula or cask without running code supplied by the package.
Start with homebrew/core and homebrew/cask, including their checked-out taps, CI jobs and installed packages.
Keep simple definitions in JSONC where that helps maintainers and keep complex builds in Ruby.

## Long-term goal

**Homebrew may evaluate package Ruby directly only inside an active sandbox in a separate child process.**
Both conditions must hold before evaluating even the first line of the file.
This includes class bodies, helpers, hooks and Ruby from historical revisions, bottles, caches and installed packages.
Trusting a tap or verifying a source checksum does not grant permission to run it in the parent.

An informational command such as `brew info` or `brew outdated` must never evaluate package Ruby, even in a child.
Read validated data from the API, a local JSONC definition, an installed snapshot or a static interpretation of the Ruby syntax tree with Prism.
An action such as `brew install` may need Ruby for a build, but resolving the package, displaying its dependencies and pouring a bottle should not require evaluating the build recipe.

## Current state (1 January 2027)

The prototype exercised three JSONC conversions in each official tap.
The checklist below tracks implementation in this stack separately from releases and official migrations.
Update it in the same commit as each step.
Keep deprecations as commented `odeprecated` calls beside their fallbacks now and uncomment them at the next release.
Decide the default for third-party taps separately at the next major release.

The first local `brew uses --formula --include-test --include-build mbw` scan of the core conversion branch reported 375 failed Ruby imports.
The current reader reports 21.
The command now returns a failure status for incomplete static scans so test-bot can distinguish them from empty results.
Resolve the missing imports before enabling the command default in a release.

## Design decisions

### Keep the formats separate

| Input | Purpose | What can run |
| --- | --- | --- |
| [Tap JSONC](../json-taps.md) | A human-maintained recipe with a [formula schema](../../data/schemas/formula.json) or [cask schema](../../data/schemas/cask.json) | Homebrew implements a fixed set of operations for each phase. |
| Tap Ruby | The existing DSL, including complex builds | Prism reads declarations. Only an isolated action may evaluate the source. |
| Signed API data | Normalised metadata for clients without a checkout | Read data and verify the digest of any source needed later. |
| Installed JSON | Platform-specific behaviour needed after installation | Preserve declarative steps, services and uninstall data. Never build from a snapshot. |
| Installation receipt | Facts about the actual installation | Use the recorded origin, version and dependencies without loading a recipe. |

Reject ambiguous package names, mismatched identity, unknown keys, duplicate keys, invalid types and unsupported operations.
Only `.jsonc` files are declarative tap recipes.
Allow comments and trailing commas in these files and reject duplicate keys.
Reserve `.json` for data such as installed snapshots and manifests.
Keep loader checks mandatory even when style checks are skipped.
Never retry a failed JSON parse as Ruby.
Keep dynamic metadata and computed caveats out of the JSON schemas.

Formula build patterns cover Autotools, CMake, Meson, Go, Rust and Zig.
Use Homebrew's standard arguments and pass literal arguments to installed programs for tests and post-install steps.
Upstream programs, build scripts and installers can still run code.
Deny network access by default for builds, post-install steps and tests.
Separate fetching from building and review network-enabled package manager operations, especially ones that can execute upstream code.

### Make the boundary enforceable

- Keep name resolution, dependency traversal, option parsing, dry runs, audit, API generation and migration on data or Prism in the parent.
  Cover paths, aliases, inline casks, old revisions and indirect loads in mixed taps.
- Accept only recognised syntax and literal values in the static reader.
  Reject unsupported expressions with the source location and check for missing fields as well as parse failures.
  Use the signed API when it is the selected source, without substituting published metadata for a changed checkout.
- Send the selected package identity, digest, target platform and requested operation to a dedicated child.
  Establish its sandbox before loading the recipe and verify the bytes it will use.
  Have the parent validate any returned data and keep executable objects out of the result.
- Use `fetch.rb`, `build.rb`, `postinstall.rb`, `test.rb` and `cask_artifact.rb` as the starting points.
  Give each action only the paths, credentials and network access it needs.
  Apply the same rules to any Ruby required by livecheck, bump commands and developer tools.
- Guard the actual evaluation sites in [Formulary](../../formulary/load.rb) and [CaskLoader](../../cask/cask_loader.rb).
  A flag, a fork alone or a sandbox around the parent is insufficient.
  [Sandbox.run_or_fork](../../sandbox/operations.rb) can fall back to a plain fork today.
  Require verified confinement for the child or refuse the action before evaluating Ruby.

## Plan

### Implementation order

- [x] `package-json` shares strict decoding, validation and style checks between the two official taps.
- [x] `installed-formula-json` reads keg and bottle snapshots and runs tests from the current recipe.
- [x] `json-tap-casks` adds cask discovery, loading, API generation and schema checks in test-bot.
- [x] `json-tap-formulae` adds formula discovery, builds, post-install steps, tests and schema checks.
- [x] `json-tap-tools` supports bottle publication and hidden authoring templates.
- [x] `prism-package-loaders` reads Ruby declarations into Homebrew's existing formula and cask models.
- [x] `json-test-bot` compares historical recipes and checks rewritten bottles across formats.
- [x] `core-bottle-json` writes installed metadata for eligible stable core builds and bottles.
- [x] `prism-core-metadata` reads compiler constraints, conditional dependencies and install helper declarations.
- [x] `migrate-installed-formulae` converts existing core kegs conservatively during updates.
- [x] `prism-previews` reads formula options and plans dry runs without executing tap Ruby.
- [x] `prism-tap-metadata` makes static reading the command default and identifies temporary exceptions.

Start the isolation work in parallel with the first PRs.
Ship the installed reader in a stable release before merging the writer or migrator.
The writer works with Ruby tap definitions too.
The first official-tap release can stop at `json-test-bot`.
This lets CI compare historical definitions without enabling the installed writer, update migration or command-wide Prism loading.
Keep the six tap conversions unpublished until that release is available and the previous stable client has been checked.
Keep the general query switch separate so that an unsupported Ruby declaration cannot block the official pilots.
[AbstractCommand](../../abstract_command.rb) lists the commands that still need package code.
Read formula options statically first.
Only a trusted installation can retry an unreadable formula for a computed option.
Test-bot can retry current dependencies with its normal loader, but historical definitions stay static.
Report unavailable fields in `brew info --json` and warn about unreadable installed or versioned formulae.
The `brew test` parent uses static metadata to check dependencies and fetch test resources.
The `test.rb` child loads the recipe to run the test.
Dry runs for `bump-cask-pr`, `bump-formula-pr`, `bump-unversioned-casks` and the API generators need the full livecheck and platform declarations.
Do not treat these temporary exceptions as satisfying the isolation goal.

### Phase 1: ship readers and pilot the official taps

- [x] Limit JSONC recipes to homebrew/core and homebrew/cask and keep third-party policy unchanged.
- [ ] Check both API and checked-out paths, including clients on the previous stable release.
- [ ] Release support for reading a format before publishing files that require it.
  Verify signed API publication, source checksums and downloads with and without the tap installed.
  Stop publication if an older supported client needs a source file it cannot read.
- [ ] Start with `anybar`, `corelocationcli` and `font-eldur` in homebrew/cask.
  Check platform filtering, artefacts, updates, uninstall and zap on a disposable machine.
- [ ] Follow with `mbw`, `uni` and `wgo` in homebrew/core.
  Preserve functional tests, dependencies, aliases, livecheck and bump behaviour.
  Check every supported bottle target and rebuild bottles so old Ruby sources do not reach new installations.
- [ ] Keep one commit per package and one definition per name.
  Compare generated metadata with the original apart from expected path, digest and bottle changes.
  Revert an individual conversion if it loses behaviour and retain support for already published data.

### Phase 2: remove stored Ruby from official installs

- [ ] Read both existing recipes and versioned `.brew/<name>.json` snapshots before enabling writes in a later stable release.
  Run `brew test` using the current tap definition or its verified download when core is untapped.
- [ ] Enable snapshots for stable core source installs and bottles, including bottles made from older builds.
  Preserve HEAD and legacy Ruby `post_install` recipes until their behaviour can be preserved.
  Keep the original recipe for `:all` bottles so the archive stays identical across platforms.
- [ ] Enable the [update migrator](../../cmd/update-report.rb) after measuring skips.
  Use the installed source and receipt, check identity and version under the formula lock and replace the source only after a successful round trip.
  Skip locked kegs quietly and retry during the next update.
  Leave unsupported, conflicting or unsafe paths alone and verify a second update changes nothing.
- [x] Retain unreadable Ruby casks and casks with uninstall hooks or steps during static Caskroom migration.
- [ ] Review Caskroom migration, uninstall and repair paths for legacy Ruby evaluation.
  On failure, stop new writes and migration while retaining both readers.

### Phase 3: enable static queries and isolated actions

- [ ] Compare each query's results with trusted fixtures and the official catalogues on every supported platform.
  Include `info`, `outdated`, `deps`, `uses`, search, installed lookups and test-bot's reverse dependency selection.
  Account for unsupported helper methods, conditional dependencies, mixins, services and caveats explicitly.
- [ ] Test files with side effects at top level, inside declarations and in action blocks.
  Check that queries and failed parses leave no marker, actions run only in a different process and the sandbox is active before the first side effect.
- [ ] Verify denied network, home directory reads and repository writes on native macOS and Linux.
  Cover a missing sandbox, nested sandboxes, malformed child results and a source changed after selection.
- [ ] Make static reads the default for new commands and remove temporary exceptions as each action moves to an isolated child.
  Report incomplete scans to CI instead of treating missing packages as an empty result.

### Phase 4: third-party taps in the next major release

- [ ] Choose opt-in or opt-out for declarative-only taps after measuring compatibility.
  A declarative-only tap must reject Ruby at discovery and lookup, including aliases, dependencies and format changes.
  A mixed tap still has to honour the same execution boundary.
- [ ] Provide a compatibility check, migration examples and actionable deprecation notices before changing defaults.
  Formula `post_install` and cask uninstall flight blocks already warn in favour of declarative steps.
  Neither legacy hook appeared in the official tap base revisions checked on 1 January 2027.
  Retain compatibility with older installations while warning about the remaining Ruby storage fallbacks.
  Do not require a wholesale rewrite of complex formulae.

## Local verification

Use a disposable prefix, isolated app and font directories and disposable copies of both conversion branches.
Set `HOMEBREW_NO_INSTALL_FROM_API=1` to test the checkout.
Bottle merging rewrites local formulae and test-bot installs and removes packages.

```sh
./bin/brew test-bot --tap=homebrew/cask --only-packages-detect
./bin/brew test-bot --tap=homebrew/core --only-packages-detect
./bin/brew test-bot --tap=homebrew/cask --only-casks --skip-online-checks anybar corelocationcli font-eldur
for formula in mbw uni wgo; do
  ./bin/brew test-bot --tap=homebrew/core --only-formulae --skip-dependents --skip-online-checks "$formula"
done
```

### Results on arm64 macOS (1 January 2027)

- Detection classified all six conversions as modifications on homebrew/cask `de54992bda5` and homebrew/core `1938b0058d0`.
- Merge queue tests compared the previous Ruby path with the new JSONC path with direct Ruby loading disabled.
  Fetch when the version or bottles changed or Prism cannot establish that they stayed the same.
- All three casks passed style, fetch, audit, install and uninstall.
  All three formulae passed dependency resolution, source build, style, audit, bottle creation and merge, reinstall, linkage and functional tests.
- The [installed metadata trial](../json-taps.md#installed-core-formulae) round-tripped 7,665 of 8,813 Ruby core recipes and retained 1,148 originals.
  Repeating the snapshot round trip with the expanded reader on 2 January succeeded for 7,911 recipes and skipped 902.
  Migration needs more information than dependency queries, so track these counts separately.
- A static scan of 8,816 core formulae with Ruby formula loading disabled reduced import failures from 375 to 21.
  The remaining formulae use multiple top-level declarations, custom base classes or computed metadata.
  A separate static scan of 7,989 casks failed to read 766 definitions.
  Keep the broad query switch separate from the preview rollout until these can be handled safely.
- `brew uses --cask --include-test --include-build mbw` reported 766 unreadable definitions out of 7,989 casks and exited with status 1.
  The first unsupported expression was a local assignment in 326 casks, interpolation in 254 and `on_system_conditional` in 120.
  Check these patterns against both macOS and Linux before enabling the default.
- A separate dry run of dependent selection reported 375 distinct import failures across the three formulae.
  It found no dependents and originally reported success.
  Repeating the `mbw` scan with Prism returned status 1 and identified the remaining 21 imports.
- These local runs skipped online audit checks and reverse dependent builds and relied on an outer sandbox.
  Repeat with the full CI matrix, native sandbox enforcement and signed API publication before rollout.

## Success criteria

- A metadata query over any supported source executes no package Ruby and produces complete results or an explicit failure.
- Every direct evaluation of a formula or cask occurs in a sandboxed child, including CI and developer commands.
- Official JSONC packages work through the same review, build, update and removal workflows as Ruby packages.
- Eligible core bottles and migrated installations retain installed behaviour without storing Ruby.
- The next major release documents how a third-party tap selects its policy and how maintainers can check compatibility.

## Open questions

- Which stable release first understands each new input and when can supported older clients stop receiving it?
- Which remaining dynamic declarations need a static equivalent to preserve query results?
- Which sandbox guarantees can be verified when Homebrew itself runs in a container or nested sandbox?
