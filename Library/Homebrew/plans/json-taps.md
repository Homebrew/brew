# JSONC formulae and casks

See the [project plan](declarative-packages/plan.md) for the Ruby execution boundary, release order and outstanding checks.

## Goal

Pilot single-file JSONC recipes in homebrew/core for formulae and homebrew/cask for casks.
Other taps keep their existing Ruby workflow.
Reading a package definition must never execute tap-provided code.
Allow individual migrations in homebrew/core and homebrew/cask while keeping Ruby definitions working.

Use the same package names, taps, trust checks and installers.
Keep the authoring format independent of the platform-specific internal API and the compact receipts stored after installation.
Use `.jsonc` for tap definitions so ordinary `.json` data files do not become packages.

## Boundaries

- Determine identity from the tap and filename. Reject ambiguous formats,
  unknown keys, duplicate keys and invalid steps before starting work.
  Never retry a JSON parse failure as Ruby.
- Separate reading metadata from fetching sources, building, post-install
  work and tests. A build can run upstream code, including configure scripts
  and Makefile recipes. Only execute those in the normal build phase.
- Use fixed build operations and Homebrew's standard arguments. Keep
  build, post-install and test network access off by default. Allow
  declarative tests and post-install commands to run installed programs
  with literal arguments. Never interpolate a shell command.
- Keep tap trust and download verification. An archive or executable
  supplied by the publisher still needs to be trusted.
- Keep JSONC recipes without bottle metadata in kegs and bottles until the snapshot writer ships.
  A JSONC installation must not need a Ruby recipe from a tap, source cache or bottle.

## Installed core formulae

Ship the installed JSON reader in a stable release before enabling the writer and migration.
Older clients expect a Ruby recipe in core bottles.
Stable core builds store a platform-specific snapshot at `.brew/<name>.json` independently of the tap recipe format.
Keep HEAD builds and formulae with a legacy Ruby `post_install` hook on the existing path.
`brew test` uses the current tap recipe or its verified download when core is untapped.

During `brew update`, use Prism to read the installed recipe without executing it.
Keep the original whenever Prism omits installed behaviour or the snapshot fails to round-trip.
A local trial on 1 January 2027 round-tripped 7,665 of 8,813 Ruby definitions in the core prototype and skipped 1,148.
For mbw, uni and wgo, migration of the original Ruby recipes produced the same JSON as building from the converted tap recipes.

## Migration evidence (31 December 2026)

Three scratch conversions in each official tap exercised the native loaders.
AnyBar, CoreLocationCLI and font-eldur installed and uninstalled. Daemonize,
Jansson and z80dasm built from source, bottled, merged checksums and poured
in a second prefix with Ruby formula loading disabled. Each archive carried
the JSONC recipe without bottle metadata. All six passed audit with the
original published metadata and generated API data.

The command tests for daemonize and z80dasm are smoke tests. Jansson's
compile-and-link test ran separately. Keep the original Ruby definitions
until their full functional tests can be preserved. A separate local tap
exercised post-install, literal arguments, standard input and output checks.

The follow-up worktrees convert mbw, uni and wgo alongside the same three
casks. These formulae keep their original functional assertions. All six
retain the same package metadata apart from the source path and digest.
The formulae built and bottled locally. Keep the published checksums in
the conversion until the release pipeline builds and pins replacements.

A Prism scan of 8,818 files under Formula at homebrew/core 06f9af8fb084
found these complete install bodies. Other stanzas may still need Ruby.

| Pattern | Formulae |
|---|---:|
| Cargo install with standard arguments | 318 |
| Python virtualenv with resources | 260 |
| npm install and link executables | 156 |
| Go build with standard arguments | 117 |
| CMake configure, build and install | 115 |
| Configure and make install, with optional make | 77 |
| Meson setup, compile and install | 74 |

## Authoring and rollout

The [tap guide](../../../docs/How-to-Create-and-Maintain-a-Tap.md#jsonc-package-definitions) describes the supported fields.
Keep the experimental flag hidden while testing the authoring workflow.

```sh
brew create --jsonc --cmake --tap=homebrew/core --set-name=example "$source_url"
brew create --jsonc --cask --tap=homebrew/cask --set-name=Example "$app_url"
```

JSONC formula templates support Autotools (default), CMake, Meson, Go, Rust and Zig.
Replace the suggested test with a functional one.
Unsupported templates fail before writing a file.
`--no-fetch` leaves the checksum blank for the author to fill in.

1. Before merging an official migration, check all target architectures,
   dependency and alias resolution, tests, livecheck and update tooling.
   Replace the Ruby file and its aliases together. Rebuild bottles to avoid
   carrying old Ruby source into newly installed kegs.
2. Test the complete signed API publication and installation cycle.
   The local trial checked serialisation, digest pinning and source paths
   without publishing packages. Check old clients before rolling out a
   source format they cannot read.
3. Verify network denial under native macOS and Linux sandboxes. The
   development environment supplied an outer sandbox and skipped nested
   enforcement tests. Package-manager fetches may run upstream code with
   network access, including Zig build logic. Audit those separately.
4. Keep projects requiring custom Ruby, resources, hooks or multi-platform
   selection in Ruby. Extend the format only when real migrations show
   a need and the same behaviour can be tested.
