# Relocatable Bottles

## Goal

Every Homebrew/core bottle pours at every prefix up to 64 bytes long.
Maximise the number that pour at any prefix and, for platform-independent
software, produce a single reproducible `:all` bottle.

- This applies on x86_64 Linux, arm64 Linux and arm64 macOS. Intel macOS
  is out of scope.
- It includes today's non-relocatable (cellar-pinned) bottles, i.e. those
  that are neither `cellar :any` nor `cellar :any_skip_relocation`.
  Exceptions must be named, justified in the formula and counted.
- Remove build paths at bottle time wherever possible. Patching a pinned
  binary at pour time helps custom prefixes but cannot make different
  archives identical.
- Keep production builds at today's prefixes while improving relocation.
  Defer expanding padded CI builds until the remaining failures are
  understood and only a longer build prefix can fix them.

This is a living document: edit or remove steps as they are implemented so
it always describes the remaining work.

End each implementation commit body with this exact line:

```text
This change is part of [`plans/relocatable-bottles.md`](https://github.com/Homebrew/brew/blob/HEAD/Library/Homebrew/plans/relocatable-bottles.md)
```

Any benchmark quoted in a commit message must be the full hyperfine
output from `brew benchmark` (using its `--exec` mode for bespoke
workloads), never hand-summarised numbers.

Changes to homebrew/core (re-marks, formula fixes, sweeps) use one commit
per formula with the subject `<formula>: <change>`, never one commit
spanning many formulae.

Pull requests must always fill in the repository's pull request
template (`.github/PULL_REQUEST_TEMPLATE.md`), never bypass it
(e.g. with `gh pr create --fill`).

## Current state (29 December 2026)

Since 6.0.21 (September 2026), Homebrew patches pinned bottles by default
when the new prefix and cellar fit. Clients can select 64-byte builds using
manifest metadata. Production bottling still uses the default prefixes.

Homebrew/brew CI pairs default and padded test-bot jobs on all three
platforms. Each job builds, bottles, reinstalls and tests `termbox` and
`bats-core` at its own prefix. Neither formula exercises a pinned dependency
closure. Padded jobs do not publish or upload bottles.

The [formula API](https://formulae.brew.sh/api/formula.json) at
[homebrew/core 31d93ca](https://github.com/Homebrew/homebrew-core/tree/31d93cabae7fc673ec2113cbe30749f73cdad540)
lists 1,122 `:all` bottles, up from 1,121 in August. All count towards
`:any_skip_relocation` on each tag below. Of the 1,245 formulae pinned on
at least one of these tags, 893 are pinned on all five.

| Tag | Bottles | `:any_skip_relocation` | `:any` | Pinned | Fully relocatable closure |
|---|---:|---:|---:|---:|---:|
| `arm64_golden_gate` | 8,535 | 4,694 | 2,836 | 1,005 (11.8%) | 4,851 (56.8%) |
| `arm64_tahoe` | 8,631 | 4,742 | 2,860 | 1,029 (11.9%) | 4,906 (56.8%) |
| `arm64_sequoia` | 8,626 | 4,726 | 2,872 | 1,028 (11.9%) | 4,899 (56.8%) |
| `x86_64_linux` | 8,646 | 3,676 | 3,852 | 1,118 (12.9%) | 4,106 (47.5%) |
| `arm64_linux` | 8,628 | 4,404 | 3,062 | 1,162 (13.5%) | 4,085 (47.3%) |

Each row counts published stable bottles for the exact tag or `:all`. The last
column requires a relocatable bottle for the formula and every recursive
runtime dependency declared for that tag, including applicable
`uses_from_macos` dependencies. These are cellar checks only. They exclude
pour-time patching and do not test formula restrictions or runtime behaviour.

Even among `:all` bottles, 702 depend on a pinned bottle on each macOS tag
and 776 on each Linux tag. Prioritise widely used dependencies. On
`arm64_tahoe`, fixing `openssl@4`, `gettext`, `glib`, `libx11`, `fontconfig`
and `python@3.15` alone would raise closure coverage to 71.7%. On Linux,
`openssl@4` and `ncurses` each appear in over 3,300 closures.

## Background: how relocation works today

Bottles are stored with `@@HOMEBREW_PREFIX@@`-style placeholders in text
files, libtool files, Mach-O load commands and ELF RPATHs/interpreters
(`keg_relocate/placeholders.rb`, `extend/os/{mac,linux}/keg_relocate.rb`).
`brew bottle` makes symlinks into the prefix relative, then scans the keg
for remaining runtime references (`dev-cmd/bottle/keg.rb`). These pin the
bottle to its build cellar. The tab lists files needing text, linkage or
binary relocation so pours can skip unnecessary work.

- Text files are rewritten wholesale, so replacements can grow.
- Mach-O load commands can grow because superenv always passes
  `-headerpad_max_install_names` (`shims/super/cc`), and install-name edits
  happen in-process via ruby-macho.
- ELF RPATHs and interpreters can grow because patchelf.rb rewrites them into
  a new segment.
- Raw binary paths cannot grow. Shorter prefixes are padded with `/` to
  preserve Perl's compiled-in path lengths and suffix offsets in ELF string
  tables ([#23962](https://github.com/Homebrew/brew/pull/23962)). Non-path
  matches fall back to trailing NUL padding. The patcher limits string
  replacement to NUL-delimited chunks of valid UTF-8 without control
  characters other than whitespace and up to 16 KiB. This empirical bound
  accommodates PHP's configure line but skips `node`'s embedded
  `config.gypi` JSON, which exceeds 21 KiB and is read by length.
- The patcher also finds complete prefixes split across `movabs` operands
  in executable x86-64 ELF sections, even when older metadata omits the
  file ([#24080](https://github.com/Homebrew/brew/pull/24080)).
- Bottling now detects paths in embedded `NAME=path` and `set NAME path`
  assignments. Pouring warns when the enclosing string exceeds 16 KiB
  ([#25166](https://github.com/Homebrew/brew/pull/25166)). Existing bottles
  with incomplete file lists may need rebottling.

`Keg#relocate_build_prefix` (`keg_relocate/build_prefix.rb`) patches each
inode once, re-signs modified Mach-O files and restores hardlinks.
`BottleSpecification#compatible_locations?` checks that both the prefix
and cellar fit in the original byte lengths. Setting
`HOMEBREW_NO_RELOCATE_BUILD_PREFIX` disables binary prefix patching.

Homebrew first enabled patching by default in #12534 (December 2021),
reverted it twice and made it opt-in in #13217 after #13209 reported hard
failures at a prefix longer than the bottled one. The length check now
prevents that case and the positive variable was removed when default-on
was restored.

Prior art: conda-forge builds packages under a long placeholder prefix (up
to 255 characters) and rewrites it at install time, including NUL-padded
replacement inside binaries, and Spack's `padded_length` configuration pads
install tree paths for the same reason so its build caches relocate. Both
validate the padded-prefix approach at scale and are useful references for
edge cases (e.g. prefixes inside length-prefixed data).

### Why bottles are pinned

The original `keg_contain?` replay covered 17 pinned and 16 relocatable
published bottles. Twelve pins came from compiled-in paths such as
`wget2`'s locale directory, `graphviz`'s plugin directory and Python's
framework prefix. Two came from stale ELF strings left by Meson or
patchelf (design decision 11), one from node-gyp build debris and one
from resolving Mach-O load commands against the live `abseil` keg.
Bottling now cleans up node-gyp artefacts and reads raw load-command names.

## Design decisions

1. Prefer removing prefix dependencies to patching binaries. When the
   contents are platform-independent, use the same placeholders on every
   platform so the archives can match byte for byte.
2. Generate relocation metadata once in CI to avoid repeating the work
   on every user's machine.
3. Keep eligibility and patching client-side so they work for published
   bottles. Pours fall back to scanning when file lists are absent.
4. Reserve the canonical 64-byte padded build prefixes for paths that
   still need room for in-place replacement after other fixes. Longer
   build prefixes risk hitting Unix socket path limits
   (`sun_path` is 104 bytes on macOS) and shebang limits.
5. Only pinned bottles need binary prefix patching. Relocatable bottles
   keep their existing pour path. Re-signing preserves
   entitlements, requirements, flags and runtime metadata
   (`codesign_patched_binary` passes `--preserve-metadata`).
6. Non-default builds record `built_prefix` in the tab. Only pinned bottles
   built at the canonical padded prefix set `padded_prefix: true` and keep
   the tag's default cellar in the formula. When loading a manifest tab,
   `Utils::Bottles.load_tab` derives the prefix from the tag or formula
   cellar. Keep these canonical prefixes stable for published bottles.
7. Keep bottles marked `padded_prefix: true` platform-specific. Relocatable
   bottles built at a padded prefix remain eligible for `:all`.
8. Default-prefix builds allow patching up to 13 bytes on arm64 macOS
   and 26 on Linux. Promise 64 bytes globally only after validating
   complete runtime dependency closures on all target platforms.
9. Retain `HOMEBREW_NO_RELOCATE_BUILD_PREFIX` as the documented escape hatch.
10. Always comment non-intuitive logic, especially padding, string-table
    offsets and codesign behaviour.
11. The checker favours relocatability where references are demonstrably
    unused. For ELF files with readable section tables, scan the interpreter,
    referenced dynamic strings and ordinary sections. Ignore stale bytes
    outside sections and unused entries in loader-owned string tables.
    Fall back to a whole-file scan for other files. A missed runtime path
    can break even a default-prefix install after the padded migration.

## Plan

### Next step: test existing bottles at different prefixes

On each target platform, test as many published bottles and their runtime
dependencies as possible. Use a fresh install prefix each time. Start with
a shorter path and a different path the same byte length as the build
prefix, then test longer paths up to 64 bytes. Record source-build fallbacks
as failures and distinguish length limits from other causes.

Run `brew linkage --test` and `brew test`, exercise installed executables
and report per-formula results with relocation enabled.
Hide the build prefix and check `relocated_build_prefix` and `relocated_files`
in the receipts of patched bottles. Include Perl module lookup through
`ack`, font configuration through `fc-match` and `fish` vendor completions.
All can fail after a successful install.

### Phase 1: maximise relocatable and `:all` bottles

1. Recheck the 71 formulae pinned on all three current arm64 macOS tags
   but marked `:any` on `x86_64_linux`, including `boost` and `binutils`.
   `abseil` and `aws-sdk-cpp` already use `:any` on all five tags.
   Re-mark proven false positives `cellar :any` in homebrew/core without
   rebuilding or changing the SHA-256. Extend ignores only where bottle
   diagnostics show a class of references is unused at runtime.
2. Recheck [Homebrew/homebrew-core#191352](https://github.com/Homebrew/homebrew-core/issues/191352)
   against the API, including ticked entries. Of 242 listed names, 151
   have `:all` bottles and 77 still have enabled formulae with separate
   bottles, including 31 ticked entries. The remaining 14 are disabled or
   no longer match a formula name. **All 77 are already marked relocatable
   on all five tags.** Their archives differ, so changing the cellar alone
   cannot produce `:all`.
3. `diffoscope` is the best tool for debugging why relocatable bottles
   fail to merge into `:all`. Install it with `brew install diffoscope`.
   Fetch two tags with different checksums using `brew fetch --bottle-tag`
   and compare the archives with `diffoscope` to see which files differ.
   The issue originally focused on Intel macOS rewriting `/usr/local`.
   Compare current macOS and Linux builds and distinguish Homebrew paths
   from intentional system paths or fallbacks. Fix recurring differences in
   `brew bottle` and isolated ones in the formula or upstream.
   - Start with `composer` 2.11.4. The `arm64_linux` PHAR matches the source
     checksum. The `arm64_tahoe` PHAR differs only where two `/opt/homebrew`
     certificate paths became placeholders. Preserve the signed archive
     intact and test the signature and certificate lookup at a custom
     prefix before removing the macOS pour restriction.
   - Look for matching cellars and checksums on all but one tag across
     homebrew/core. Both `phpbrew` and `contentful-cli` have four matching
     tags. Only the formula source and SBOM differ between the `phpbrew`
     Tahoe and Golden Gate archives. Try a fresh rebuild first.
   - Check generated files separately. The `git-number` bottles differ in
     three man pages. Keep genuine platform differences such as
     `xorgproto`'s `Xpoll.h` definitions platform-specific.
4. Rebuild candidates together across the target tags and test the shared
   bottle on each platform. Let `brew bottle --merge` produce `:all` for a
   new version or rebuild with multiple tags, identical cellars and SHA-256
   digests and no `padded_prefix: true` marker. Follow up on existing
   test-bot and merge warnings when a formula loses `:all`. Publication
   continues with platform bottles.

### Phase 2: fix relocation at current build prefixes

1. Work through the failures above and the cases in
   [Completeness](#completeness-making-every-pinned-bottle-relocatable).
   Fix scanner and patcher gaps, decide the glibc strategy and retire or
   justify default-prefix restrictions. Test fresh default-prefix bottles
   at different install prefixes with the build prefix unavailable.
2. Prioritise the widely used dependencies identified above. Prefer
   executable-relative lookups upstream, environment fallbacks or moving
   baked-in paths into generated text files. These changes also help
   prefixes longer than 64 bytes.
3. Rebottle affected formulae at the current build prefixes and repeat the
   sweep. Report full runtime closure coverage by tag and install prefix,
   alongside `:all` gains and losses. Identify the remaining failures caused
   solely by binary paths that cannot grow.

### Phase 3: reassess the need for longer CI build prefixes

Only expand padded CI builds on platforms where length limits still block
the 64-byte goal after Phases 1 and 2. On other platforms, skip the runner
and catalogue migrations and proceed to Phase 5.

1. Extend the paired jobs to cover pinned dependency closures and
   path-length-sensitive builds. Build at 64 bytes, then pour the fresh
   bottles and runtime dependencies into a separate shorter or default
   prefix. Hide the build prefix and repeat the runtime checks above.
   Exercise both manifest and local bottle metadata. Compare bottle JSON
   across builders to check that `:all` bottles such as `bats-core` still
   merge during the transition from default to padded prefixes.
2. Resolve socket, shebang and build-path failures specific to padded builds.
   Gate publication on client support for symbolic cellars and padded tab
   metadata, including when relocation is disabled.
3. Once the padded builds pass, move homebrew/core test-bot builds to
   padded prefixes and retain the shorter-prefix tests. Start with
   x86_64 Linux, then arm64 Linux and finally arm64 macOS.

### Phase 4: catalogue migration (homebrew/core)

1. Let version bumps and autobumps replace old pinned bottles. Track the
   share of pins built at 64 bytes per tag using `built_prefix` and
   `padded_prefix` from the manifest. Track `:all` gains and losses separately.
2. Rebottle remaining pins in dependency order, prioritising those blocking
   the most installations. Until then, old pinned dependencies can force
   source builds on padded CI runners. Existing `:any` and
   `:any_skip_relocation` bottles already pour there.
3. Repeat the install-prefix tests in homebrew/core CI (`workflow_dispatch`)
   on every rebottled pin and its runtime dependencies. Publish per-formula
   results for each target platform.

### Phase 5: extend the default to 64 bytes

Once every target closure can pour at prefixes up to 64 bytes, apart
from named exceptions, document the single global limit in
`docs/Bottles.md`, `docs/Installation.md` and homebrew/install messaging.
Retain `HOMEBREW_NO_RELOCATE_BUILD_PREFIX`.

## Completeness: making every pinned bottle relocatable

Track each remaining case to resolution or a named exception.

1. **Files patchelf must skip.** Files with `protodesc_cold` or `.bun`
   sections can retain raw RPATHs. Check that in-place patching preserves
   loader offsets and run `bun` from a shorter prefix in the validation sweep.
2. **Scanner blind spots.** Audit compressed, serialised and length-prefixed
   data at bottle time. Separator padding preserves offsets but can change
   path comparisons. Test Rust and Go binaries, `node`'s V8 snapshot
   ([#23808](https://github.com/Homebrew/brew/issues/23808)) and embedded
   scripts that exceed the patcher's size limit. Fix unsafe cases per formula.
3. **glibc.** Homebrew skips patchelf because it breaks the dynamic linker.
   Test in-place prefix patching on hosts that need brewed glibc. Keep a
   named exception if the linker cannot be relocated reliably.
4. **`pour_bottle? only_if: :default_prefix`**. Re-test these gates even for
   relocatable bottles. `screenfetch` already has an `:all` bottle.
   - Both systems use the gate for `ocaml`, `ocaml@4` and `screenfetch`.
   - macOS also gates `composer`.
   - Linux also gates `apptainer`, `bazel`, `bazel@7`, `bazel@8`, `pgloader`
     and `qtbase`.
5. **Prefixes longer than 64 bytes.** Only bottles that still need a longer
   binary replacement fall back to source because of prefix length.

Audit formulae whose fresh bottles are neither relocatable nor patchable.
Require an in-formula annotation naming the reason so the exceptions stay
visible and countable.

## Success criteria

- 0 bottles on current tags that are neither relocatable nor patchable,
  minus the named exceptions list.
- Outside those exceptions, `brew install` pours the entire runtime closure
  at any prefix up to 64 bytes and the installed software passes its tests.
- Every active candidate in Homebrew/homebrew-core#191352 ships as `:all` or
  has a recorded reason for separate bottles. No unexplained losses of
  `:all` coverage during the padded migration.
- Default-prefix pours are measurably faster than before the metadata-driven
  pour (`brew benchmark` at implementation: 1.67x faster end-to-end on a
  5,000-file synthetic keg, relocation cost itself dropping from ~320ms to
  ~1ms), with gains accruing as bottles are rebottled with metadata.
- CI fails when a formula regresses from relocatable-or-patchable without an
  annotation.

## Open questions

- Which differences recur across the 77 `:all` candidates and could be
  fixed once in `brew bottle`?
- After fixing relocation at current build prefixes, how many dependency
  closures still require a longer build prefix on each platform?
