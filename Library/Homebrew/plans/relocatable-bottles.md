# Relocatable Bottles

## Goal

Test Linux and arm64 macOS bottles in parallel, starting with the most
frequently installed formulae. Make every bottle and its runtime
dependencies work at permitted prefixes shorter than the platform
default (`/home/linuxbrew/.linuxbrew`, 26 bytes on Linux and
`/opt/homebrew`, 13 bytes on macOS). Prioritise `:all` bottles before
tackling longer prefixes.

Give `glibc` and all versioned `glibc@*` formulae first priority on Linux
so that we can retire [Homebrew/glibc-bootstrap](https://github.com/Homebrew/glibc-bootstrap).

## Long-term goal

Every Homebrew/core bottle pours at every permitted prefix up to 64 bytes
long. Maximise the number that pour regardless of prefix length and, for
platform-independent software, produce a single reproducible `:all` bottle.

- This applies on x86_64 Linux, arm64 Linux and arm64 macOS. Intel macOS
  is out of scope.
- Homebrew rejects `/` and `/usr` at startup on every platform. It may
  also forbid prefixes known to fail on a particular platform. On macOS,
  `brew install` rejects `/usr/local` when running natively as arm64
  but allows it for x86_64 under Rosetta 2. Document and check each
  restriction once per platform, separately from per-formula results.
- Cover all cellar-pinned bottles, including those verified at shorter
  prefixes (`cellar: :any_shorter`).
  Exceptions must be named, justified in the formula and counted.
- Remove build paths at bottle time wherever possible. Patching a pinned
  binary at pour time helps custom prefixes but cannot make different
  archives identical.
- Keep production builds at today's prefixes. Test and fix bottles locally
  with agents before adding CI checks or changing build prefixes. Use CI
  for regression prevention once the local results are reliable.

This is a living document: edit or remove steps as they are implemented so
it always describes the remaining work.

End each implementation commit body with this exact line:

```text
This change is part of [`plans/relocatable-bottles.md`](https://github.com/Homebrew/brew/blob/HEAD/Library/Homebrew/plans/relocatable-bottles.md)
```

Any benchmark quoted in a commit message must be the full hyperfine
output from `brew benchmark` (using its `--exec` mode for bespoke
workloads), never hand-summarised numbers.

Group related work into branches and pull requests with 100 to 1,000
added lines before splitting the stack. Keep one commit per brew branch.
For homebrew/core, create a separate worktree and group related formula
updates on a branch with one commit per formula. Use the subject
`<formula>: <change>`. Squash follow-up changes into the original commits,
including after pushing.

Pull requests must always fill in the repository's pull request
template (`.github/PULL_REQUEST_TEMPLATE.md`), never bypass it
(e.g. with `gh pr create --fill`).

## Current state (29 December 2026)

Since 6.0.21 (September 2026), Homebrew patches pinned bottles by default
when the new prefix and cellar fit. Clients can select 64-byte builds using
manifest metadata. Production bottling still uses the default prefixes.

Homebrew/brew CI pairs default and padded test-bot jobs on all three
platforms. Each job builds, bottles, reinstalls and tests `termbox`,
`bats-core` and `chibi-scheme` at its own prefix. The last of these
exercises shorter-prefix verification for a pinned bottle. Padded jobs
do not publish or upload bottles.

In homebrew/core, test-bot limits shorter-prefix trials to new bottles
eligible for publication. It skips trials for `CI-no-bottles`,
`CI-syntax-only`, `CI-published-bottle-commits` and manual builds without
uploads. Homebrew/brew CI uses `--test-default-formula` to exercise the
same check without publishing.

Before merging a newly built platform bottle pinned to the default
Cellar, test-bot tries a separate pour at 25 bytes on Linux or 12 bytes
on arm64 macOS. The sandbox hides the build installation while keeping
Homebrew's code and the bottle files readable. Test-bot checks the
receipts, runs `brew linkage --test` across the trial Cellar and runs the
formula test. Homebrew/brew CI writes `any_shorter` to the bottle JSON
only after a successful trial with unchanged checksums. Failures and
unavailable trials leave the pin in place and the ordinary reinstall
still runs.

Homebrew/core logs verified tags and digests but retains the original
Cellar. Homebrew 7.0.25 treats `any_shorter` as a path and can build from
source even at the default prefix. Once support from
[#25276](https://github.com/Homebrew/brew/pull/25276) has been in a stable
release long enough for users to update, enable marking for publishable
bottles in `test_bot/formulae/reinstall.rb` before backfilling older ones.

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
binary relocation so pours can skip unnecessary work. The formula inside a
local bottle has no bottle stanza. For these pours, read relocatability
from the embedded receipt or the cellar in the separate bottle JSON.
For published bottles the formula's cellar remains authoritative.

- Text files are rewritten wholesale, so replacements can grow.
  Preserve signed PHP archives even when a shebang makes them look like
  text. Restore placeholders in older bottles when pouring.
- Mach-O load commands can grow when the linker reserves enough space.
  Superenv and `Formula#xcodebuild` pass `-headerpad_max_install_names`,
  but some builds bypass both. Install-name edits happen in-process via ruby-macho.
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
  In static libraries, Mach-O C strings and ELF byte strings can follow
  instructions without a NUL. Apply the same checks from the section
  boundary. For ELF interpreters use the start of the `PT_INTERP` segment.
  The x86-64 glibc loader also has a copy of its system directory after
  a CPU table. Match the exact NUL-terminated keg library directory in
  `.rodata` so `--list-diagnostics` reports the path the loader uses.
- Bottling and pouring both detect complete prefixes split across `movabs`
  operands in executable x86-64 ELF sections. The patcher also checks
  files omitted by older metadata ([#24080](https://github.com/Homebrew/brew/pull/24080)).
- Bottling detects paths in embedded `NAME=path` and `set NAME path`
  assignments, including CLISP's `%MAGIC%` marker. Pouring warns when
  the enclosing string exceeds 16 KiB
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
5. Only pinned bottles need binary prefix patching. Both pinned and
   relocatable bottles can need Mach-O linkage changes. On Apple Silicon
   use ruby-macho to sign individual binaries. Sign sealed frameworks
   in place with `codesign --preserve-metadata` after signing their
   contents, innermost framework first. If this fails on Apple Silicon,
   report the error and use ruby-macho to sign the executable. This
   fallback cannot restore the resource seal.
6. Non-default builds record `built_prefix` in the tab. Only pinned bottles
   built at the canonical padded prefix set `padded_prefix: true`. Omit
   the cellar or use `:any_shorter` after verification. When loading a
   manifest tab, `Utils::Bottles.load_tab` derives the prefix from the tag
   or formula cellar. Keep the canonical prefixes stable for published bottles.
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

### Next step: relocate glibc and retire glibc-bootstrap

On older Linux hosts, pour Homebrew's `glibc` before installing tools
that need it. This breaks the cycle where building `glibc` requires
tools that already need a newer libc. Its only formula dependency,
`linux-headers@6.8`, already has `:any_skip_relocation` bottles.

The [Ubuntu 22.04 trial](https://github.com/Homebrew/brew/actions/runs/52999209699/job/164102141488)
reached the linkage check at 25 bytes. Resolve the missing `libgcc_s.so.1`
and `libstdc++.so.6` for `binutils`, `zstd` and `gmp`. Fix the undeclared
`glibc` linkage in `xz` before requiring `:any_shorter` in this job.

1. Make `glibc` and every `glibc@*` bottle work at shorter prefixes.
   Confirm the [local glibc checks](#local-glibc-checks) for `glibc` and
   `glibc@2.17` in both native Ubuntu 22.04
   [test-bot jobs](../../../.github/workflows/tests.yml).
   Keep `glibc@2.13` out of CI. Drop it from homebrew/core once
   [#25285](https://github.com/Homebrew/brew/pull/25285) raises the minimum
   glibc version to 2.17 and x86-64 Linux builds of the portable formulae
   switch to `glibc@2.17`.
   Keep skipping patchelf for glibc because it breaks the dynamic linker.
   Keep the cellar pins while binary paths cannot grow.
2. In homebrew/core, install Bison and Python 3 only for `glibc` source
   builds. Remove all seven `bootstrap-*` resources and the
   `/tmp/homebrew` setup and cleanup from the [glibc formula](https://github.com/Homebrew/homebrew-core/blob/main/Formula/g/glibc.rb).
   The versioned formulae already use host tools. Build and test each
   formula with the CI host toolchain and repeat the shorter-prefix
   tests with fresh bottles. Check that portable Ruby still builds
   against the versioned bottles.
3. Once the core changes have shipped and no glibc formula or CI build
   uses the bootstrap releases, archive
   [Homebrew/glibc-bootstrap](https://github.com/Homebrew/glibc-bootstrap).
   Keep existing releases available for older checkouts.

#### Local glibc checks

On 1 January 2027, tested the published bottles from
[homebrew/core 15c67f9](https://github.com/Homebrew/homebrew-core/tree/15c67f91314a215d431869507b4d8ad552a0ab03)
in isolated QEMU Linux guests with the build prefix absent. After replaying
the manifest file lists, all five passed `brew install`, `brew linkage --test`
and `brew test` on Ubuntu 22.04 at 15 and 25 bytes and at a different
26-byte prefix. All dependencies poured from bottles. These results are
provisional.

| Formula | Version | Tag | Bottle SHA-256 |
|---|---|---|---|
| `glibc` (`glibc@2.39`) | 2.39_3 | `x86_64_linux` | `a57694c63ba96a18a99cb36b89230dba095702983dbbcc2247e3275d31cbb97b` |
| `glibc` (`glibc@2.39`) | 2.39_3 | `arm64_linux` | `5332e2f1e23b352f691abe85df17e9ab803e408453d71c98587ce9787a109f7e` |
| `glibc@2.17` | 2.17 (rebuild 2) | `x86_64_linux` | `1b4516afa04ed7341f416d9985d4c00383870a0220ba2ee4a50f3b5b5a2e7ee6` |
| `glibc@2.17` | 2.17 (rebuild 2) | `arm64_linux` | `817037cf7a74199e46bbb83673f435ddd127dfd3cff49ff526d2695bbdfb0e27` |
| `glibc@2.13` | 2.13_1 (rebuild 1) | `x86_64_linux` | `31d20a8fdda7a0a2cbe777d1339c9972ef50166bc5141445feb509043ac6ec48` |

- The [CI check](../../../.github/scripts/test-glibc.sh) uses a fresh
  25-byte prefix per formula before installing `gnu-tar`. With GCC and
  Make disabled, installing `zstd` 1.6.0 pulled in `glibc` automatically.
  On a 2.35 host, the executable required `GLIBC_2.38` and successfully
  compressed and decompressed a test string.
- Versioned glibc supplies its own loader and builds with host tools.
  Adding implicit dependencies on GCC and current glibc to `glibc@2.17`
  previously pulled in 12 dependencies on Ubuntu 22.04. Both versioned
  bottles now install on their own.
- Each loader found its own `libc.so.6`. The 2.39 loaders reported the
  installed library directory in `--list-diagnostics` on both architectures.
  Check this separately from `--list`, which worked even when diagnostics
  still reported the build path.
- `libc.so.6`, `getconf` and `locale` reported the expected versions.
  `localedef` generated `en_US.UTF-8` and `locale charmap` returned `UTF-8`.
- A static consumer linked against each keg's `libc.a` failed to open a
  private library by name until that keg's `ldconfig` added its directory
  to the cache. Use a fresh prefix per version. The 2.17 and 2.39 loaders
  both use `etc/ld.so.cache` under the prefix. The 2.13 loader uses its
  own keg's `etc/ld.so.cache`.

On arm64 Ubuntu 24.04, a local `glibc@2.17` 2.17 bottle
(`195f7aece591e225d6724e1caece7fbed45e028bea34c97b5d57cec14303a2a7`)
passed at all three lengths. Link the static consumer with the Ubuntu
22.04 GCC 11 runtime. GCC 13's `libgcc_eh.a` requires `_dl_find_object`,
which glibc 2.17 lacks.

### Test Linux and macOS bottles in parallel at shorter prefixes

Run the sweep independently on both Linux architectures and each
supported arm64 macOS release. Start macOS testing alongside the Linux
glibc work. Include pinned and `:all` bottles. Record any remaining
exceptions before moving on to `:all` conversions.

#### Priorities and progress

Rank the full catalogue by
[90-day homebrew/core install events](https://formulae.brew.sh/api/analytics/install/homebrew-core/90d.json),
highest first. Include dependency installs and exclude `--HEAD` builds.
Use the same global ranking on each platform, skipping inapplicable
formulae. When a dependency blocks a high-ranked formula, fix it first
and retest the affected installs. Include new and unranked formulae at
the end. Save the ranking, date range and core revision for retests.

Track published bottles and verified installs separately for each tag.

- Read `bottle.stable.files` from the
  [formula API](https://formulae.brew.sh/api/formula.json). Use the exact
  tag or `all`. Count `:any_skip_relocation`, `:any`, `:any_shorter` and
  remaining pins separately. The first two have the same prefix coverage.
  Count `:all` once per formula across platforms. Report
  missing bottles, unsupported platforms and disabled formulae separately.
- For each prefix length, count a formula as verified when it and its
  runtime dependencies pour and pass the checks below. Pinned bottles
  can work at shorter prefixes and relocatable bottles can have pinned
  dependencies. Report coverage twice, once by formula count and once
  weighted by 90-day installs. Use all applicable formulae as the base.
  Keep failures, provisional results and untested formulae separate.

The 30 December 2026 [snapshot](https://github.com/Homebrew/homebrew-core/tree/98bafe2fee56b1eb68f146cbdefa5bee4a959656)
contains 8,817 formulae. On Golden Gate, 69 of 8,644 enabled stable
formulae were absent from the 90-day ranking. At 64 bytes `openssl@4`
blocks 2,097 published runtime closures on `arm64_golden_gate`, 3,259 on
`x86_64_linux` and 3,256 on `arm64_linux`.

#### Local test procedure

1. Use a brew checkout outside the build prefix so that hiding the prefix
   leaves the checkout accessible. On each target platform, manually create
   a fresh prefix for each trial and symlink its `bin/brew` to the checkout's
   `bin/brew`. Put the new `bin` first in `PATH`.
   Give concurrent installs separate writable caches. Retry apparent
   download failures serially before classifying them.
2. Hide the build prefix on an isolated host. On Linux test 15 and 25
   bytes with a different 26-byte path as a control. On arm64 macOS use
   a writable directory such as `/opt/hb` (7 bytes) and test the 12-byte
   boundary with a different 13-byte path as a control. Use a physical
   directory for the prefix because `bin/brew` resolves symlinks. Keep
   it outside `HOMEBREW_TEMP`.
   Linux and macOS CI use a fresh directory under `/opt/hb` per trial.
   Homebrew's Docker images provide `/opt/hb` for `linuxbrew`. During
   setup for eligible builds, test-bot tries to create it if missing.
   Only GitHub-hosted runners retry with non-interactive `sudo` after a
   permission error. If setup fails, test-bot warns once and skips the
   trials. On self-hosted runners without write access to `/opt`, provide
   `/opt/hb` in the image with mode `0700` and the runner user as owner.
   If the default prefix is still visible, record results as provisional.
   Also build local bottles in a disposable prefix and move it aside
   before pouring them elsewhere. Before installing, check that
   `brew --prefix` and `brew --cellar` point into the trial prefix.
   An existing `Cellar` in the checkout can be shared unintentionally.
3. With relocation enabled, check the formula and its runtime dependencies.
   Count a source fallback as a failure and distinguish length limits from
   missing bottles and formula restrictions. Check `poured_from_bottle` in
   every receipt and `relocated_build_prefix` and `relocated_files` for
   patched bottles. Run `brew linkage --test`, `brew test` and the installed
   executables. Check Perl module lookup with `ack`, font configuration with
   `fc-match` and vendor completions with `fish`.
4. Record the formula, version, bottle digest, tag, prefix length and
   result. Retest changed bottles and affected dependants. Match the
   test to the bottled revision. A newer core checkout can cause
   `brew test` to reject a successful pour before running the test.
   Separate failures of test-only dependencies from runtime failures.
   Have agents reproduce failures locally, fix them, rebottle where
   necessary and rerun affected dependants. Check apparent successes for
   accidental use of the original prefix. Repeat for every formula on
   each applicable platform and record any remaining exceptions.
5. Once clients support `:any_shorter`, backfill it in homebrew/core for
   each pinned platform tag that passed the above checks. Match the exact
   published digest and retain the manifest, checksum, rebuild and revision.
   Exclude provisional results, local rebuilds and patch-only replays.
   Keep explicit custom Cellar paths. Mark proven unrestricted bottles
   `:any` or `:any_skip_relocation` instead. Retest every new digest.
   Monitor test-bot's shorter-prefix failures and extend coverage to
   the shorter paths and same-length controls above. A normal same-prefix
   reinstall provides no evidence for this marker.

#### Catalogue checks at 64 bytes

The 1 October to 30 December 2026 ranking covers 8,698 of the 8,817
formulae in the snapshot above. All enabled formulae have stable releases.

| Target | Disabled | Unsupported | Missing bottle | Pour restricted | Too long | Eligible | Eligible with dependencies |
|---|---:|---:|---:|---:|---:|---:|---:|
| `arm64_golden_gate` | 173 | 157 | 5 | 4 | 998 | 7,480 | 4,838 |
| `arm64_linux` | 166 | 194 | 5 | 9 | 1,091 | 7,352 | 4,014 |
| `x86_64_linux` | 166 | 182 | 5 | 9 | 1,046 | 7,409 | 4,032 |

These are bottle selection checks with fallback tags. The last column
also checks recursive runtime dependencies, resolving aliases such as
`python` and `openssl`. Linux was simulated on macOS. Repeat on native
hosts before counting any successful pours.

#### Local results on arm64 macOS

On Golden Gate, replaying relocation on extracted `termbox` and
`openssl@4` bottles produced the expected Mach-O paths and valid
signatures at 7, 12 and 13 bytes. `openssl version -d` found the new
configuration path with `DYLD_LIBRARY_PATH` pointing to the extracted
libraries. The unmodified `hello` binary ran too. Repeat with real
pours on a host with a writable short prefix and no library overrides.

The initial check of 8,641 enabled stable formulae on Golden Gate in a
64-byte prefix found 4,834 eligible to pour. Another 3,652 had a runtime
closure that would require a source build and 155 had no matching bottle.
These checks use brew's bottle selection, including fallbacks to older
tags. They do not establish that a pour works.

Of the first 973 applicable formulae by install events, 447 were blocked.
The remaining 526 and the next 120 eligible formulae were tried in fresh
prefixes at both lengths. The default build prefix was visible, so the
586 passes at both lengths are provisional.

| Prefix bytes | Poured | Passed initial checks | Test dependencies blocked | Other test failures | Install failures |
|---:|---:|---:|---:|---:|---:|
| 50 | 645 | 590 | 44 | 11 | 1 |
| 64 | 641 | 587 | 44 | 10 | 5 |

A second sweep tried the first 1,000 eligible formulae without a keg in the
earlier trial directories and all 50 eligible formulae without install
events. Failed installs can appear in both sweeps. At both lengths, 979
passed receipt, linkage and formula checks using published bottles.
The default prefix was still visible. A further 12 passed with local
`pkgconf` or `openssl@4` bottles for test dependencies.

| Prefix bytes | Passed | Missing test dependencies | No test | Failed tests | Failed installs |
|---:|---:|---:|---:|---:|---:|
| 50 | 982 | 43 | 3 | 20 | 2 |
| 64 | 979 | 43 | 3 | 20 | 5 |

A third sweep used the 30 December snapshot. It covered the next 1,000
ranked candidates without a keg in the earlier trials and the remaining
unranked candidate, `eventpp`. At both lengths 946 passed the receipt,
linkage and formula checks after retries. The default prefix was still
visible, so these results are provisional. A separate repeat of `ack`
also ran under the system Perl at both lengths.

| Prefix bytes | Passed | Missing test dependencies | No test | Failed tests | Failed installs |
|---:|---:|---:|---:|---:|---:|
| 50 | 947 | 37 | 1 | 15 | 1 |
| 64 | 946 | 37 | 1 | 15 | 2 |

Run `fzf-make` with a terminal, use a short temporary directory for
`stripe-mock`'s socket and include `Abstract` in the core checkout for
`portable-ruby`. All three then passed. A failed test alone does not
establish a relocation failure. For example, `libsepol` could not
download its test resource even on a serial retry.

#### Follow-ups from the local trials

- Rebottle `unar` and `molten-vk` with the Xcode linker change. Local
  bottles with the relinked frameworks and dylib poured from a hidden
  50-byte build prefix into 64 bytes with both embedded and separate
  receipts. The latter dependency also unblocked `libkrun@1`, `krunkit`,
  `podman`, `astro` and `ncnn`. The current `libkrun` no longer needs it.
- Relink `v8` 16.0.141.27 with more Mach-O header space. At both lengths
  its GN build left too little room for dylib IDs under `libexec`.
- Rebottle `clisp` 2.49.92_1 and `fpc` 3.2.4. The published launcher
  used the original CLISP library and Free Pascal could not find the
  system unit. A local CLISP build from 64 bytes and a bottle with
  `fpc.cfg` regenerated at 50 bytes ran their test programs at both
  lengths with the build prefixes hidden.
- Test static consumers too. A local `openssl@4` 4.1.1 bottle from a
  hidden 64-byte prefix passed linkage and formula tests at both lengths
  even before the fix. Only a program linked to `libcrypto.a` exposed the
  stale private directory. It now finds the installed directory.
- With the 64-byte build prefix hidden, `fc-match` selected a font using
  the new configuration after pouring local `gettext` and `fontconfig`
  bottles at both lengths. `pkgconf` found a newly installed `.pc` file.
  Keep test home directories short. Long socket paths broke `pueue` and
  `plakar` even though both worked with shorter homes at the same prefixes.
- Rebottle `unibilium` 2.1.4 with the optional terminfo path recorded.
  Static and shared consumers found a new entry at both lengths with the
  build prefix hidden. Update the formula test to allow repeated slashes
  when the destination is shorter.
- Local rebuilds of `lua`, `luajit`, `libxml2` and `findutils` worked at
  both lengths with the build prefix hidden. `xmllint` resolved a document
  through the new XML catalogue and `glocate` found a new file without
  `-d`. Check `pcsc-lite` socket paths with a running service.
- Rebottle `chisel` 2.0.1. The published framework's install name could
  not grow to 64 bytes. At 50 bytes the Python test passed but
  `codesign --verify` failed. Rebuilding with the Xcode linker change
  and preserving the resource seal fixed both cases with the 50-byte
  build prefix hidden. Check signatures as well as linkage with a
  read-only `_CodeSignature/CodeResources`. Inherited write access can
  hide signing failures during bottling and pouring.
- Retest the following homebrew/core changes on published bottles after
  rebuilding. Local bottles worked at both lengths with the build prefix
  hidden.
  - `fish` 4.10.0 now resolves its vendor directories from the running
    shell. `fisher` worked and `complete -C` found a completion added
    after the pour. Start with a clean build prefix. If `etc/fish`
    already exists, the bottle can omit the directory and the shell
    falls back to its compiled paths.
  - `makensis` 3.13 found its stubs relative to the native executable
    without `NSISDIR`. The published binary embeds UTF-32 paths.
  - `idris2` 0.8.0 missed the Prelude. Set `IDRIS2_PREFIX` in the launcher
    and keep the build path out of the serialised `IdrisPaths` module.
    Check a compiler API consumer as well as the formula test.
  - `lemon` 3.55.0 looked for `lempar.c` in the build cellar. Installing
    the template beside the executable let it generate a parser without
    patching the source. Explicit and grammar-specific templates worked too.
- `topgrade` only looked for default macOS prefixes when upgrading
  formulae, even with the new brew first in `PATH`. Its cask step found
  both installations. Recheck `bazelisk`, `miniupnpc`, `minio` and `tgenv`
  on an isolated host before attributing their failures to relocation.

### Phase 1: maximise relocatable and `:all` bottles

1. Recheck the 71 formulae pinned on all three current arm64 macOS tags
   but marked `:any` on `x86_64_linux`, including `boost` and `binutils`.
   `abseil` and `aws-sdk-cpp` already use `:any` on all five tags.
   Re-mark proven false positives `cellar :any` in homebrew/core without
   rebuilding or changing the SHA-256. Extend ignores only where bottle
   diagnostics show a class of references is unused at runtime.
   [Homebrew/homebrew-core#335672](https://github.com/Homebrew/homebrew-core/pull/335672)
   marked 103 bottles across 52 formulae as `:any` without rebuilding.
   - Recheck the 99 Linux archives from 50 formulae on native hosts. At 50
     and 64 bytes the loader paths relocated and the only old paths
     were unused ELF data. Test the binaries and their dependencies on
     both architectures before treating those results as final.
   - The Tahoe and Sequoia bottles of `protobuf@29` and `protobuf@33`
     retain an Abseil header name in diagnostics. Both generated C++
     at 50 and 64 bytes on Golden Gate. Retest on the original OS versions.
2. Check every formula with `cellar: :any_skip_relocation` on **any**
   platform. Compare the remaining tags for placeholders, load commands,
   absolute symlinks and live binary paths. Mark a tag `:any` if it still
   needs ordinary relocation and `:any_skip_relocation` only if it needs
   none. Verify every tag independently.
   Among enabled stable formulae with separate bottles on the five tags,
   4,462 have at least one skipped tag and 1,724 skip on every available
   tag. None of the multi-tag candidates have identical archives across
   all their tags. Investigate archive differences even after the cellar
   markers agree.
3. Recheck [Homebrew/homebrew-core#191352](https://github.com/Homebrew/homebrew-core/issues/191352)
   against the API, including ticked entries. Of 242 listed names, 151
   have `:all` bottles and 77 still have enabled formulae with separate
   bottles, including 31 ticked entries. The remaining 14 are disabled or
   no longer match a formula name. **All 77 are already marked relocatable
   on all five tags.** Their archives differ, so changing the cellar alone
   cannot produce `:all`.
4. `diffoscope` is the best tool for debugging why relocatable bottles
   fail to merge into `:all`. Install it with `brew install diffoscope`.
   Fetch two tags with different checksums using `brew fetch --bottle-tag`
   and compare the archives with `diffoscope` to see which files differ.
   The issue originally focused on Intel macOS rewriting `/usr/local`.
   Compare current macOS and Linux builds and distinguish Homebrew paths
   from intentional system paths or fallbacks. Fix recurring differences in
   `brew bottle` and isolated ones in the formula or upstream.
   - Comparing both archives for 91 relocatable formulae with two distinct
     checksums across five tags found three where only a signed PHAR
     differed. Replaying bottling with the original PHARs for `composer`,
     `easyengine` and `pie` reproduced the Linux digests on Golden Gate.
     `brew bottle --merge` produced local `:all` bottles. PHP verified their
     signatures at 50 and 64 bytes and Composer used the new certificate
     file. Rebuild together on native hosts and check the full dependency
     closures before lifting Composer's macOS pour restriction.
   - Rebuild `docbook`, `docbook-xsl` and `phpbrew` together across tags.
     Only the SBOM or bundled formula differed. Fresh Golden Gate builds
     of all six candidates matched across 50 and 64 bytes.
   - Recheck `abi3audit`, `mpremote`, `telegram-send`, `yamlfix` and `yapf`
     when updating `platformdirs`. Only the example prefix in a regular
     expression comment differed. Check the wheel's SBOM too.
   - Check generated files separately. The `git-number` bottles differ in
     three man pages. Keep genuine platform differences such as
     `xorgproto`'s `Xpoll.h` definitions platform-specific.
5. Rebuild candidates together across the target tags and test the shared
   bottle on each platform. Let `brew bottle --merge` produce `:all` for a
   new version or rebuild with multiple tags, identical cellars and SHA-256
   digests and no `padded_prefix: true` marker. Follow up on existing
   test-bot and merge warnings when a formula loses `:all`. Publication
   continues with platform bottles.

### Phase 2: support longer install prefixes with current builds

After the `:all` work, repeat the sweep at install prefixes longer than
each platform's default, up to 64 bytes. Keep production build prefixes
unchanged while identifying which paths still cannot grow.

1. Work through the failures above and the cases in
   [Completeness](#completeness-making-every-pinned-bottle-relocatable).
   Fix scanner and patcher gaps. Remove or justify default-prefix
   restrictions. Test fresh default-prefix bottles at different install
   prefixes with the build prefix unavailable.
2. Use the same 90-day install ranking for both platforms. Prefer
   executable-relative lookups upstream, environment fallbacks or moving
   baked-in paths into generated text files. These changes also help
   prefixes longer than 64 bytes.
3. Rebottle affected formulae at the current build prefixes and repeat the
   sweep. Report full runtime closure coverage by tag and install prefix,
   alongside `:all` gains and losses. Identify the remaining failures caused
   solely by binary paths that cannot grow.

### Phase 3: prevent regressions and reassess CI build prefixes

Defer broader CI coverage until the local sweep and fixes in Phases 1 and 2
are repeatable across homebrew/core, including formulae without install
events. Start with a small non-blocking check on existing runners. Replay
known good and broken bottles to check for false positives and false
negatives before making regressions blocking.
Keep broad sweeps local. Any additional CI capacity should be short-lived.

Only expand padded CI builds on platforms where the remaining failures
need more room for binary paths. On other platforms, skip the runner and
catalogue migrations and proceed to Phase 5.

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
3. Use one production build per tag. Once the pilot passes, move
   homebrew/core test-bot to the padded prefix in dependency order.
   A default-prefix `:any_shorter` dependency cannot grow to 64 bytes.
   Prepare both build and runtime dependencies first, including tools
   needed to bootstrap the builders. Roll out on Linux and arm64 macOS
   in parallel. Test the same archive at the default and shorter prefixes
   with the build prefix hidden. Retire the paired pilot jobs after migration.

### Phase 4: catalogue migration (homebrew/core)

1. Let version bumps and autobumps replace old pinned bottles. Track the
   share of pins built at 64 bytes per tag using `built_prefix` and
   `padded_prefix` from the manifest. Track `:all` gains and losses separately.
2. Rebottle remaining pins in dependency order, prioritising those blocking
   the most installations. Until then, old pinned dependencies can force
   source builds on padded CI runners. Existing `:any` and
   `:any_skip_relocation` bottles already pour there.
3. Repeat the local install-prefix tests on rebottled pins and their
   runtime dependencies. Use a short, targeted CI run to confirm the
   migration on each platform, then retire any extra jobs.

### Phase 5: extend the default to 64 bytes

Once all but the named exceptions can pour at permitted prefixes up to
64 bytes, document the global limit and each platform's forbidden prefixes
in `docs/Bottles.md`, `docs/Installation.md` and homebrew/install messaging.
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
   Rebottle `lua` and `luajit` to pick up detection of module search
   templates. Check `luajit -b`, `lpeg` and `luv` at the new prefix. The
   published bottles can pass linkage checks and still miss their modules.
   Rebottle `libxml2`, `findutils` and `pcsc-lite` for paths created after
   installation. Keep `babl`, `gitg` and `glade` pinned on x86-64 Linux
   until their split instruction operands no longer need patching.
3. **[glibc](#next-step-relocate-glibc-and-retire-glibc-bootstrap).**
   - Repeat the [local glibc checks](#local-glibc-checks) for each
     new bottle. Defer 64-byte testing until Phase 2.
   - At 64 bytes the Linux `binutils` and `gcc@12` closures are eligible.
     The pins in `gawk`, `gnu-sed`, `make` and `python@3.11` and their
     dependencies, including `m4` for `bison`, can wait until that phase.
   - Check host ABI compatibility separately. On both Linux tags the
     published assembler, `gawk` and `libpython3.11.so` require
     `GLIBC_2.38` symbols. The GCC 12 driver and `cc1` require
     `GLIBC_2.35`. Even `make`, `sed` and `m4` require `GLIBC_2.34`.
     Verify these tools run on older hosts after pouring `glibc`.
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

- On each supported Linux architecture, `brew test-bot` verifies that
  `glibc` and every applicable `glibc@*` pour at shorter prefixes.
  Source and bottle builds no longer use `Homebrew/glibc-bootstrap`.
- 0 bottles on current tags that are neither relocatable nor patchable,
  minus the named exceptions list.
- Outside those exceptions, `brew install` pours the entire runtime closure
  at any permitted prefix up to 64 bytes and the installed software passes
  its tests.
- Every active candidate in Homebrew/homebrew-core#191352 ships as `:all` or
  has a recorded reason for separate bottles. No unexplained losses of
  `:all` coverage during the padded migration.
- Default-prefix pours are measurably faster than before the metadata-driven
  pour (`brew benchmark` at implementation: 1.67x faster end-to-end on a
  5,000-file synthetic keg, relocation cost itself dropping from ~320ms to
  ~1ms), with gains accruing as bottles are rebottled with metadata.
- Once verified locally, CI catches regressions from relocatable or
  patchable without an annotation, within existing runner capacity.

## Open questions

- Which differences recur across the 77 `:all` candidates and could be
  fixed once in `brew bottle`?
- After fixing relocation at current build prefixes, how many dependency
  closures still require a longer build prefix on each platform?
