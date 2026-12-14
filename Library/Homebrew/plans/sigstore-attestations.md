# Sigstore Attestations

## Goal

Every Homebrew/core bottle is verified against its Sigstore build provenance
before it is poured, by default, with no `gh`, no GitHub token and no GitHub
API request on users' machines.

- Verification is pure Ruby, local and works offline from a cache.
- Bundles come anonymously from GitHub Packages alone, inside the one
  manifest Homebrew fetches for each bottle. A valid cache hit makes no
  network request.
- Every manifest read for a Homebrew/core bottle is checked against a
  digest from the formula or the signed JSON API.
- Only Homebrew's publishing jobs need GitHub attestation access and a
  token, and only to upload bundles to GitHub Packages.
- Wherever verification is enabled, missing or invalid provenance is fatal.
  `HOMEBREW_NO_VERIFY_ATTESTATIONS` remains the documented escape hatch.

This is a living document: edit or remove steps as they are implemented so
it always describes the remaining work.

End each implementation commit body with this exact line:

```text
This change is part of [`plans/sigstore-attestations.md`](https://github.com/Homebrew/brew/blob/HEAD/Library/Homebrew/plans/sigstore-attestations.md)
```

Any benchmark quoted in a commit message must come from `brew benchmark`
(using its `--exec` mode for bespoke workloads), summarised with its numbers
in at most one paragraph of prose rather than pasted in full.

Pull requests must always fill in the repository's pull request template
(`.github/PULL_REQUEST_TEMPLATE.md`), never bypass it (e.g. with
`gh pr create --fill`).

## Current state (14 December 2026)

### Client

- `attestation.rb`: `Homebrew::Attestation.check_formula_attestation`
  verifies the bundle published with a Homebrew/core bottle
  (`Bottle#attestation_bundle`) in Ruby, with no credentials, `gh` or
  request. A bottle published without a bundle raises
  `MissingAttestationError` and a bottle from any other tap
  `UnsupportedTapError`. Nothing in an install shells out to `gh`, reads
  a GitHub token or calls GitHub's attestation API.
- Policy is the expected claims table below, applied by
  `Attestation.verify_bottle_bundles`, which publishing shares. The
  statement must name the formula checksum and a subject equal to the
  bottle filename (any tag of the same name and version for `:all`
  bottles), under Homebrew/core's policy or, failing that, the policy
  for `trailofbits/homebrew-brew-verify` backfill attestations with the
  subject `<SHA-256 of bottle URL>--<filename>` and `BACKFILL_CUTOFF`.
  An invalid bundle is deterministic, so nothing is retried.
- `download_queue.rb`: `DownloadQueue#enqueue(check_attestation:)` joins
  the bottle's download with that of the manifest holding its bundle and
  runs `Utils::Attestation.check_attestation` once both are there, as the
  bottle's `:verifying` phase. Staging waits for it.
- `utils/attestation.rb` maps failures to `CannotInstallFormulaError`,
  whose message says whether the attestation is missing or invalid, why,
  to run `brew update`, where to report it and how to opt out.
  `UnsupportedTapError` is ignored, as is a bottle with no attestation
  on a system Homebrew no longer builds bottles for (decision 14).
- Verification is on for everyone: `FormulaInstaller` verifies unless
  `HOMEBREW_NO_VERIFY_ATTESTATIONS` is set. `HOMEBREW_VERIFY_ATTESTATIONS`
  is ignored and hidden from the manpage. Both carry a commented-out
  `odeprecated` in `env_config.rb`, to be deprecated at the next major
  release. `brew tests` sets the opt-out, as the fixtures' bottles have
  no attestation.
- `dev-cmd/verify.rb`: `brew verify` fetches the manifest holding a
  bottle's bundle and verifies it as an install does, for the checksum in
  the formula. It does not download the bottle. `brew verify --tap`
  sweeps every bottle of a tap, which Homebrew/core's
  `attestation-sweep.yml` does daily.
- `Bottle#github_packages_manifest_resource` (`Resource::BottleManifest`)
  fetches a manifest anonymously: by the digest the API or the bottle
  block gives, which it is checked against, or else the OCI image index
  through the mutable tag `manifests/<version>[-<rebuild>]`, which is
  only parsed. Bottle blobs are fetched by digest and checked against the
  formula SHA-256.
- `Bottle#github_packages_platform_manifest_resource` is the bottle's own
  manifest: the one the API names or, for a client that starts from a
  bottle block, the one its downloaded index lists, fetched by that
  digest. `Resource::BottleManifest#attestation_bundle` reads the
  `sh.brew.attestation` annotation from it.
- The cached manifests are the bundle cache. One fetched by digest is
  named for that digest, checked against it whenever it is read and
  deleted if it does not match, so a cached bottle is verified and
  installed with no request. `brew cleanup` removes a bottle's manifests
  when it removes the bottle.
- `Attestation.verify_bundle` uses Homebrew's `attestation/verifier.rb`,
  Ruby's standard library and OpenSSL to verify offline against
  `attestation/trusted_root.json` and enforces the expected claims below.
  The vendored Sigstore dependencies have been removed. The verifier
  checks each distinct bundle once per process, under each trust policy
  it is tried against.
- `sigstore-trusted-root.yml` checks that trusted root against
  Sigstore's TUF repository daily, with python-tuf, and opens a pull
  request when it has changed. Its canary jobs verify the newest
  Homebrew/core bottles daily with `main` and with the latest stable
  tag. `docs/Homebrew-brew-Maintainer-Guide.md` has the rotation policy.

### Publishing

- `github_packages.rb`: `GitHubPackages#upload_bottles` builds an OCI layout
  (image index, one image manifest per bottle tag, config and bottle layer)
  and pushes it with `skopeo copy --all`. Given bundles by
  `brew pr-upload --attestation-bundle`, it verifies one for every bottle
  it builds, as an install would, and writes it as the `sh.brew.attestation`
  annotation of that bottle's per-platform manifest. The four Homebrew/core
  signing workflows pass it their bundles, so bottles uploaded since
  5 December 2026 are published with their bundle.
- Bottles uploaded before then have the bundle the GitHub API listed for
  them, which `brew mirror-attestations` published and pinned (PR 11). It
  was removed with Homebrew/core's `mirror-attestations.yml` once every
  current bottle that needs an attestation had one published.
- Homebrew/core signs in `publish-commit-bottles.yml`,
  `dispatch-build-bottle.yml`, `dispatch-rebottle.yml` and, when it is
  dispatched with `upload`, `create-replacement-pr.yml`. Each runs
  `actions/attest` over the bottle tarballs immediately before
  `brew pr-upload`, so the bundle is on the runner (the action's
  `bundle-path` output) when bottles are uploaded.
- The `brew tap-new` workflow template (`tap-new-publish.yml`) attests
  between `brew pr-pull --no-upload` and `brew pr-upload`, and in a GitHub
  Packages tap, which `brew tap-new` creates by default, passes the
  bundles with `--attestation-bundle`. A `--github-releases` tap has no
  manifest to hold a bundle, so its attestations are only in GitHub's
  attestation store.

### Measurements

Single samples from one network against production services. PR 7 repeated
the manifest requests properly, below.

| Check | Result |
|---|---|
| Anonymous `GET /repos/Homebrew/homebrew-core/attestations/<digest>` | 200 in 0.4 to 2.9 s, limited to 60 requests per hour |
| Anonymous organisation list and `bulk-list` | 401 |
| `bulk-list` with a token for 221 and 164 digests | 97 matches each, the newest, with no cursor; 404 from an organisation with no attestation of any |
| GitHub Packages `GET .../referrers/<digest>` | 404 `MANIFEST_UNKNOWN`: Referrers API unsupported |
| Anonymous manifest request to `ghcr.io` | 0.12 to 0.13 s on a warm HTTP/2 connection, 0.17 to 0.21 s with a new one, never compressed |
| Anonymous blob request | 307 to `pkg-containers.githubusercontent.com`: 0.15 s warm, 0.37 s with two new connections |
| `hello` image index | 15.3 KB for six bottle tags |
| Current bundle | v0.3 JSON, Rekor v1 `dsse` entry with inclusion promise, proof and checkpoint, no timestamp authority response |
| Bundle size | 10.8 KB for one subject, 17.4 KB (9.2 KB gzipped) for 35 subjects across seven formulae: about 200 bytes per extra subject |
| Bundles per formula | `hello`: two for six bottle tags (five tags share the publishing run's bundle); `figlet`: 13 for 13 tags, as backfilled and `dispatch-build-bottle` bottles have one each |
| Backfilled bundle | `application/vnd.dev.sigstore.bundle+json;version=0.2` with a certificate chain, 10.8 KB |

Verifier comparison on 16 November 2026, with Ruby 4.0.9 and OpenSSL 4.0.3
on a shared M5 Max running macOS 27.2.1. Cold timings use hyperfine with
three warm-ups and 20 runs per command; warm timings use 1,000
verifications and load timings use 20 fresh processes. Times are mean ±
standard deviation. The former gem was extracted from `origin/main` into
ignored scratch files for comparison, without restoring the dependency.

| Measurement | Former `sigstore` 0.3.0 wrapper | Homebrew verifier |
|---|---|---|
| Non-blank, non-comment lines in loaded verifier files and wrapper | 7,865 | 437 |
| Load and trust initialisation | 55.696 ± 7.399 ms | 1.892 ± 0.959 ms |
| Cold `brew ruby`, one fixture | 644.4 ± 36.3 ms | 611.6 ± 38.5 ms |
| Cold `brew ruby`, all four fixtures | 684.0 ± 45.1 ms | 564.5 ± 41.1 ms |
| Warm verification, per bundle | 1.406 ± 0.201 ms | 1.144 ± 0.095 ms |

Line counts use the `$LOADED_FEATURES` difference, including loaded
`protobug` code and excluding standard libraries. Load and warm timings
meet decision 1's speed trigger; cold process timings are noisy and do not
establish an install-time improvement. All four fixtures agree with the
former gem. Of 44 differential calls, seven acceptances and 35 rejections
agree; two reproduce one deliberate difference: Homebrew rejects a proof
size that disagrees with its signed checkpoint. Trust-window probes also
confirm that Homebrew enforces both boundaries at the integrated time.
These stricter checks do not establish a net security improvement without
independent review.

Signer identities seen so far: `publish-commit-bottles.yml`,
`dispatch-build-bottle.yml` and `dispatch-rebottle.yml` at
`refs/heads/main` and `refs/heads/master` and `create-replacement-pr.yml`
at `refs/heads/main` of Homebrew/homebrew-core
(repository ID 52855516, owner ID 1503512, `workflow_dispatch`) and
`backfill_signatures.yml` at `refs/heads/main` and `refs/heads/backfill` of
trailofbits/homebrew-brew-verify (repository ID 754716714, owner ID
2314423). All ran on GitHub-hosted runners.

Checked on 20 November 2026 against the policy of PR 6:

| Sample | Result |
|---|---|
| Bundles from the attestation API for the first and last bottle tags of 23 formulae, verified in full | 45 of 45 bottles accepted |
| Rekor signing certificates of one random bottle from each of 200 random formulae, identity claims only | 200 of 200 bottles accepted; 243 certificates |
| Those 243 certificates by ref | 162 `main`, 63 `master` (26%), 18 backfill `main` |

Before `master` and `backfill` were allowed, the first sample rejected
`cowsay` (signed from `master` in December 2024) and the backfilled
`aalib` bottle for `x86_64_linux` (signed from `backfill`).

Checked on 27 November 2026 for PR 7, anonymously against production.
The packages are `ca-certificates`, `figlet`, `aalib`, `sl`, `fortune`,
`cmatrix`, `cowsay`, `h264bitstream`, `hello`, `jq` and `wget`:

| Check | Result |
|---|---|
| Untagged versions of the 11 packages, requested by digest | 501 of 501 served |
| Superseded indexes among them, which no tag reaches | 97, all byte for byte; the oldest was replaced in April 2021 |
| What those 97 `--keep-old` rewrites changed | nothing already listed: every descriptor kept its digest and only new ones were added |
| Per-platform manifests that only a superseded index lists | none among the 501, so not observed |
| All 115 versions of `ca-certificates`, tagged or not | byte for byte by digest |
| `Accept` header | must name the stored media type: an index requested as a manifest, a manifest as an index, `*/*` and no header all return 404 |
| Download counting | one per manifest `GET`, by tag or by digest, against the version served, shown within two minutes; a 404 for a wrong `Accept` counts too and `HEAD` does not |
| Package overview total and daily chart | the sum of every version, tagged or not: 172,281,244 for `ca-certificates` against 172,281,185 summed from its versions a minute earlier |
| Published API | `bottle_manifest_checksum` for 804 of 8,574 `arm64_tahoe` bottles |
| `ca-certificates` requests in the last week | 799,770 for the per-platform manifest the API pins and 140,844 for the tagged index |
| Largest manifests served, of 300 random formulae and the 40 with most dependencies | index 1.18 MB (`rtabmap`); per-platform manifest 724 KB with one 646 KB annotation (`virt-manager`) |
| Bundle as an annotation value | about 1% larger than the file: 17.5 KB for 35 subjects |
| Largest possible bundle | about 210 KB: `actions/attest` signs at most 1,024 subjects |
| Pull-through proxies `ghcr.nju.edu.cn`, `ghcr.m.daocloud.io` and `ghcr.1ms.run` | index by tag, index by digest and per-platform manifest by digest all byte for byte |
| Flat mirror `mirrors.ustc.edu.cn/homebrew-bottles` | index by tag only and 404 by digest, so `brew` falls back to GitHub Packages |
| Clients from 3.1.0 to 7.0.16 | read only the annotations of an index's descriptors when installing, never a descriptor's `digest` or `size` |

Each request its own `curl` process, as the download queue runs them, on
the machine of the verifier comparison above. The connection was noisy:
three runs gave means this scattered but minimums within 5% of each
other.

```console
$ brew benchmark --exec -- --warmup 3 --runs 30 --shell=none ...
Benchmark 1: hello index by tag (15260 bytes) (30 runs)
                mean     ±       σ          min     …     max
  Wall Time    295.3 ms  ±   192.7 ms     196.8 ms  …   933.9 ms
  Memory         4.7 MiB ±     0.0 MiB      4.6 MiB …     4.8 MiB

Benchmark 2: hello index by digest (15260 bytes) (30 runs)
                mean     ±       σ          min     …     max
  Wall Time    218.6 ms  ±    84.0 ms     184.7 ms  …   645.8 ms           -26.0%
  Memory         4.7 MiB ±     0.0 MiB      4.6 MiB …     4.8 MiB           -0.6%

Benchmark 3: hello per-platform manifest by digest (3400 bytes) (30 runs)
                mean     ±       σ          min     …     max
  Wall Time    213.7 ms  ±   104.2 ms     171.9 ms  …   589.4 ms           -27.6%
  Memory         4.6 MiB ±     0.0 MiB      4.6 MiB …     4.7 MiB           -1.2%

Benchmark 4: wget index by tag (58149 bytes) (30 runs)
                mean     ±       σ          min     …     max
  Wall Time    307.0 ms  ±   132.8 ms     215.9 ms  …   737.5 ms            +4.0%
  Memory         4.8 MiB ±     0.0 MiB      4.7 MiB …     4.8 MiB           +1.7%

Benchmark 5: wget index by digest (58149 bytes) (30 runs)
                mean     ±       σ          min     …     max
  Wall Time    252.3 ms  ±    69.2 ms     203.2 ms  …   445.4 ms           -14.6%
  Memory         4.7 MiB ±     0.0 MiB      4.7 MiB …     4.8 MiB           +0.5%

  Warning: The first benchmarking run for this command was significantly slower than the rest (348.3 ms). This could be caused by (filesystem) caches that were not filled until after the first run. You are already using the '--warmup' option which helps to fill these caches before the actual benchmark. You can either try to increase the warmup count further or re-run this benchmark on a quiet system in case it was a random outlier. Alternatively, consider using the '--prepare' option to clear the caches before each timing run.

Benchmark 6: wget per-platform manifest by digest (10685 bytes) (30 runs)
                mean     ±       σ          min     …     max
  Wall Time    335.8 ms  ±   263.7 ms     170.2 ms  …  1173.2 ms           +13.7%
  Memory         4.7 MiB ±     0.0 MiB      4.6 MiB …     4.8 MiB           -0.3%

Benchmark 7: ffmpeg-full index by tag (631314 bytes) (30 runs)
                mean     ±       σ          min     …     max
  Wall Time    368.4 ms  ±   110.7 ms     267.2 ms  …   655.3 ms           +24.8%
  Memory         4.8 MiB ±     0.1 MiB      4.7 MiB …     4.9 MiB           +1.7%

Benchmark 8: ffmpeg-full index by digest (631314 bytes) (30 runs)
                mean     ±       σ          min     …     max
  Wall Time    357.9 ms  ±   108.6 ms     254.2 ms  …   570.5 ms           +21.2%
  Memory         4.8 MiB ±     0.1 MiB      4.7 MiB …     4.9 MiB           +2.5%

Benchmark 9: ffmpeg-full per-platform manifest by digest (111837 bytes) (30 runs)
                mean     ±       σ          min     …     max
  Wall Time    247.8 ms  ±    50.5 ms     217.2 ms  …   417.3 ms           -16.1%
  Memory         4.7 MiB ±     0.0 MiB      4.7 MiB …     4.8 MiB           +0.4%
```

By their minimums, a digest costs nothing over a tag and the per-platform
manifest is 13% to 21% quicker to fetch than the index it replaces.

### Prior art

Andrew Nesbitt's survey
[Signing and Attestations Across Package Registries](https://nesbitt.io/2026/10/30/signing-and-attestations-across-package-registries.html)
(October 2026) lists Homebrew's attestation check as opt-in and no surveyed
registry client as checking attestations by default at install time. Its
lessons shape this plan:

- A valid signature only proves a Sigstore identity signed. The verifier
  must supply the expected identity, and npm's trust configurations were
  attacked through being bound to a repository name instead of its ID.
- Attestations prove which workflow published, not that the workflow was
  honest: the first malicious Ultralytics releases carried valid ones.
- PEP 740 lets attestations arrive after the file, so collectors must
  re-fetch. A missing bundle is therefore never cached.
- conda's CEP 50 lists attestation digests in signed repodata, the closest
  analogue to the manifest digests below.

## Threat model and trust policy

Trusted:

1. The Homebrew/brew checkout delivered by `brew update`: code, Homebrew's
   verifier and the pinned Sigstore trusted root.
2. The JWS-signed JSON API, or the user's tap checkout, which supplies each
   bottle's expected SHA-256.
3. Sigstore's public-good instance: the Fulcio CA, the Rekor and certificate
   transparency logs and the timestamp authority.
4. GitHub's OIDC issuer and hosted runners executing the allow-listed
   workflows on `main` of Homebrew/homebrew-core.

Untrusted: everything served by GitHub Packages (blobs, manifests, tags and
referrers), the network, `HOMEBREW_ARTIFACT_DOMAIN` and
`HOMEBREW_BOTTLE_DOMAIN` mirrors, the local cache and the bundle bytes
themselves.

A legacy `HOMEBREW_BOTTLE_DOMAIN` mirror fails closed, as decided on
15 December 2026: its user who can reach neither a manifest at the mirror
nor GitHub Packages is refused the bottle and nothing is skipped for
them. PR 7 found such a mirror holding manifests by tag only, so its
users already fetch every pinned manifest from GitHub Packages. The
operator lets `ghcr.io` through or sets `HOMEBREW_NO_VERIFY_ATTESTATIONS`.

A bottle is accepted only if its bytes hash to the formula's SHA-256 and
that digest was signed by an allow-listed Homebrew workflow run and logged
publicly. An attacker who can change checksum metadata (a malicious push to
the tap, the API signing key or the API host) or the registry still needs
the publishing workflow to sign their bottle.

Out of scope, and documented as such:

- A compromised allow-listed workflow or its inputs produces valid
  attestations. Bottles are built in pull request CI and attested by the
  publishing workflow, so the provenance says "published by this workflow
  from `main` at commit X", not "built from source revision Y". The bottle
  manifest's `org.opencontainers.image.revision` annotation does name the
  tap revision a bottle was built at, but it is a different commit from the
  signed one (`29209e1` against `0da385d` for `hello` 2.12.3) and the
  manifest is unauthenticated. The signed commit is recorded, not enforced,
  although the bottle manifest digest below at least authenticates the
  manifest's build revision.
- Rolling back to an older, still valid bottle needs control of the checksum
  metadata too and is not detected.
- Withholding or corrupting bundles denies service: verification fails
  closed.

Accepted for systems Homebrew no longer builds bottles for (decision 14):

- On Intel macOS and on macOS versions older than the oldest supported, a
  bottle with no attestation installs unverified with no warning. There an
  attacker who can change the checksum metadata and the registry does not
  need the publishing workflow to sign their bottle, as for every user
  before attestations.

Accepted for third-party taps, which are a stretch goal (decision 12):

- Until PR 22 no third-party tap bottle is verified on the new path.
- A tap bottle with no attestation installs unverified with no warning,
  also for users who opted in (decision 14). Whoever can change a tap's
  bottle and its checksum need not sign the bottle, as before attestations.
- From PR 22, a tap bottle whose block has no `manifest_sha256` is fetched
  by tag, so whoever controls the registry, a mirror or the tag can remove
  its bundle. The bottle then installs unverified with no warning, as every
  tap bottle does today for users who have not opted in.

Expected claims:

| Claim | Homebrew/core | Backfill |
|---|---|---|
| OIDC issuer | `https://token.actions.githubusercontent.com` | same |
| Repository | `Homebrew/homebrew-core`, repository ID 52855516, owner ID 1503512 | `trailofbits/homebrew-brew-verify`, repository ID 754716714, owner ID 2314423 |
| Signer workflow | `publish-commit-bottles.yml`, `dispatch-build-bottle.yml`, `dispatch-rebottle.yml` or `create-replacement-pr.yml` | `backfill_signatures.yml` |
| Ref | `refs/heads/main`, or `refs/heads/master` if signed before 10 November 2026 | `refs/heads/main` or `refs/heads/backfill` |
| Runner | GitHub-hosted | GitHub-hosted |
| Signing time | inside the certificate's validity and signed by the log, or by a timestamp authority once Rekor v2 bundles are supported | same, and no later than `BACKFILL_CUTOFF` |
| Statement | in-toto v1 with a SLSA provenance v1 predicate | same |
| Subject digest | SHA-256 of the downloaded tarball, equal to the formula's | same |
| Subject name | the bottle filename, which binds formula, version, tag and rebuild; any tag of the same name and version for `:all` | `<SHA-256 of bottle URL>--<filename>` |

The mirror census in PR 11 must confirm the workflow and ref lists against
every published bottle before PR 6's allow-list is final. Homebrew/homebrew-core
signed from `master` until `main` became its default branch in 2025, and its
workflows stopped accepting `master` on 9 November 2026
([Homebrew/homebrew-core#324453](https://github.com/Homebrew/homebrew-core/pull/324453)),
so a `master` signature is only valid before 10 November 2026: a `master`
branch created later cannot sign. Some backfill bundles were signed from a
`backfill` branch, which `BACKFILL_CUTOFF` bounds like the rest. Since PR 13
nothing retries a bundle the policy rejects, so a workflow or ref missing
from the list costs an install: publishing applies the same policy first.

## Design decisions

1. Use Homebrew's verifier for the exact Rekor v1 DSSE bundle form its
   signers produce, behind `Attestation.verify_bundle`, required lazily.
   OpenSSL handles hashing, signatures and X.509 path validation; only
   encodings and protocol glue are implemented in Ruby. The comparison
   above met the original code-size and loading-speed replacement triggers:
   94.4% less loaded verifier and wrapper code, with no new gems. It does
   not establish greater overall security. Independent security review and
   PR 17's catalogue sweep remain rollout gates. Reject other forms,
   including Rekor v2, until a real Homebrew fixture and a reviewed
   timestamp-authority design are available; PR 15's canary detects that
   transition. The first dry run of `brew mirror-attestations` over the
   whole catalogue, on 6 December 2026, found a form the fixtures lacked:
   Rekor signed a `Timestamp:` line in its checkpoints until early 2024,
   and the verifier rejected the 56 current bottles of nine formulae
   attested in February 2024, e.g. those of `sshpass`. It now accepts that
   line and no other, and a spec verifies a real bundle that has it.
2. Verification is always offline. The bundle carries its own Rekor proof
   and the trusted root is pinned in the repository, so installs make no
   Rekor, Fulcio, TUF or GitHub API request. A Sigstore or GitHub API outage
   can only stop publishing.
3. GitHub Packages is the only client-side source. The bundle travels as
   an annotation in the bottle's per-platform manifest, and the client
   fetches that manifest by digest in place of the index it fetches today,
   so verification adds no request and the download shrinks. Homebrew
   already carries multi-KB JSON that way (`sh.brew.tab`). The digest
   comes from the signed JSON API; a client without one starts from the
   digest in the bottle block and fetches the index first. Both digests
   are mandatory for Homebrew/core bottles and optional for third-party
   taps.
4. Performance is a design constraint, not a later optimisation: no extra
   request for API installs and one, overlapping the bottle download, for
   clients that start from a bottle block; none on a cache hit; and added
   wall-clock that does not grow with the number of bottles installed in
   parallel. A client downloads only its own platform's copy of a bundle
   and cryptographically verifies each distinct bundle once per process,
   however many bottles it covers.
5. Publish bundles where they are created. `brew pr-upload` receives the
   bundle from `actions/attest` and uploads it with the bottle, before the
   bottle commit lands, so no bottle is installable before its bundle is
   retrievable. The attestation API is used once, by an authenticated job
   that mirrors bundles for bottles already published.
6. The same verifier and policy run at publish time and at install time.
   Nothing is published or mirrored that a client would reject, so policy
   or trusted root drift breaks a publishing job, not users.
7. Bundles are untrusted wherever they come from, including the cache, and
   are fully verified on every use. Content addressing is for integrity and
   caching convenience, never for trust.
8. Identity is tighter than `gh --repo`: workflow allow-list, ref, numeric
   repository and owner IDs and hosted runners.
9. Every PR is small, independently mergeable and behaviour-neutral for
   users who have not opted in, until the rollout PRs. The existing opt-in
   keeps working throughout for Homebrew/core: the `gh` path is removed
   only once the new path covers every Homebrew/core bottle.
10. Rollout gates are measured by Homebrew's own CI and a catalogue sweep,
    not by new user telemetry. A failed gate holds the rollout at its stage
    rather than weakening verification.
11. `HOMEBREW_NO_VERIFY_ATTESTATIONS` already exists and is the opt-out at
    every stage. From PR 5 every fatal verification message names it as the
    workaround, until the stable stage has soaked, and specs prove it is
    honoured on every path.
12. Third-party taps are a stretch goal, left to the final PRs (21 and 22)
    so nothing else waits for them. Their manifests are pinned regardless:
    `brew pr-upload` writes `manifest_sha256` for every tap, and a pinned
    manifest's bundle cannot be removed on the registry side. Attestation
    stays opt-in for a tap. A tap opts in with an `attestations.json`
    file in its root that holds `{ "required": true }`, as decided on
    15 December 2026: `brew tap-new` writes it for a GitHub Packages tap
    and an existing tap's author adds it once its bottles are attested.
    The digest could not be the mark, as every tap that uploads gets one,
    and reading a tap's workflows for `--attestation-bundle` was rejected.
    Nothing reads the file until PR 22. Whoever can write to the tap
    could delete it, which is accepted, as decided on 16 December 2026:
    they can change the formula too, so a record of it in the user's
    trust store would stop nothing. A private repository cannot attest
    this way, as GitHub signs its attestations with an instance that
    has no transparency log, so `brew tap-new --private` generates
    workflows that attest nothing. Bundles are verified against the
    GitHub repository
    that the tap's remote names, or the one that the bottles are
    uploaded to when `brew pr-upload` has a remote that is not on
    GitHub, and there is no API fallback.
    That is all a tap's policy checks: any workflow, ref or runner of the
    repository can sign, as whoever can write to it can change the
    formula and its checksum anyway. `brew pr-upload` refuses a bundle
    that does not verify. Until PR 22 nothing verifies a tap's bottle
    when it is installed, so whoever can replace that bottle and its
    checksum need not sign it, and a block with no digest is fetched by
    tag, so its bundle can be removed unnoticed: accepted risks in the
    threat model above.
13. Only bottles of current formula versions matter. Superseded versions
    are neither mirrored nor counted in coverage.
14. An attestation is required only on systems Homebrew still builds
    bottles for: Linux and Apple Silicon macOS from the oldest supported
    version. For Intel macOS and older macOS versions a bottle published
    without an attestation cannot be replaced by one that has one: nothing
    builds it any more and rebottling its formula drops it. 14,626 of the
    52,943 current bottles (28%) are for such systems, as were 14 of the 16
    bottles with no attestation among the 389 of the first 64 formulae.
    `Attestation.required?` holds the rule. Where it does not hold, an
    install still verifies the attestations a bottle has and fails if none
    of them is valid, but installs a bottle that has none with no warning:
    a missing attestation is fatal or it is nothing.
    Only a Homebrew/core bottle can need one. A third-party tap may build
    for any system and is not known to attest until PR 21 (decision 12), so
    a tap bottle that has no attestation installs with no warning on every
    system, where users who opted in were refused it before. So does one
    whose tap cannot be attested, e.g. for its custom remote, which used to
    warn. A tap bottle's attestation that does not verify is still fatal.
    The rule follows the system that installs and not the bottle's tag, so
    removing a formula's newer bottles from the metadata does not make a
    supported system accept an unattested one. No system needs a rule that
    nothing can be attested, as the verifier runs wherever `brew` does.
    Six formulae have no Apple Silicon bottle for the oldest supported
    macOS, so supported systems pour their bottle for an older one, which
    must then be attested. Five cannot be built on a newer macOS
    (`maximum_macos`) and the transparency log has an entry signed by an
    allow-listed workflow for each of their bottles, so none is a problem,
    but the coverage report would count such a bottle with those for
    systems no longer built for. The sixth, `portable-ruby`, is still
    built for the oldest macOS on purpose and its four bottles verify, so
    the rule requires an attestation of it everywhere. `brew
    vendor-install` does not verify one: it takes the checksum from the
    Homebrew/brew checkout.

### Distribution format

Chosen on 13 November 2026: the bundle is an annotation on the bottle's
per-platform manifest, and the client fetches that manifest alone. PR 7
confirmed what GitHub Packages serves and counts and PR 8 pushes such
manifests.

- `brew pr-upload` writes each bottle's bundle into its per-platform
  manifest, not the index, and the digest of the index into the bottle
  block.
- The API generator writes the digest of each platform's manifest, as
  `bottle_manifest_checksum` beside `bottle_checksum`, in that platform's
  file
  (`api/internal/packages.<tag>.jws.json`), which already holds exactly
  one bottle checksum per formula. It holds no manifest digest today.
- A client installing from the API fetches its per-platform manifest by
  that digest, checks the bytes against it and reads its tab and bundle
  from that one file. It never fetches the index.
- A client with no API digest (a tap checkout under
  `HOMEBREW_NO_INSTALL_FROM_API`, or a third-party tap) fetches the index
  by the bottle block's digest, checks it and then fetches the
  per-platform manifest the index lists, beside the bottle download.
- A bottle with neither digest, which once PR 11 is complete can only be
  a third-party tap's, is fetched by tag as today.

The options compared, with the letters used while choosing. C was chosen:

| Option | Where the bundle lives | Extra requests per bottle | Bottles already published |
|---|---|---|---|
| A | Annotation in the bottle index, stored once per bundle | 0 | index rewritten once |
| C | Annotation on the bottle's per-platform manifest, fetched by digest in place of the index | 0 | new platform manifest and index rewritten once |
| E | As C, with the index still fetched first | 1 | as C |

Three more were discarded earlier:

- B embedded a standard OCI 1.1 artifact manifest in the index through
  `data`. It cost 1.8 times A's bytes, no existing tool reads a bundle
  there and an artifact has one `subject` where a Homebrew bundle covers
  many bottles.
- D put the bundle behind the standard referrers tag
  `sha256-<platform manifest digest>`. It leaves existing indexes alone
  and standard tools can list the bundles, though not verify them, as
  they expect the attested subject to be the image and not the bottle
  tarball. But the tag is mutable and outside the manifest digest pin, so
  a bundle can be removed unnoticed, a bottle can be published without
  one, every bottle tag adds a tagged package version that clutters the
  package page and is left behind on deletion, and it needs a request per
  bottle.
- A plain referrers chain of tag, artifact manifest and blob needs two or
  three requests per bottle.

Sizes in KB of what a client on `arm64_golden_gate` downloads per package,
measured on 13 November 2026 with exact bundles for these packages:

| Package | Bottle tags | Bundles | Index today | A: index | C: platform manifest | E: both |
|---|---|---|---|---|---|---|
| `hello` | 6 | 2 | 15.3 | 45.1 | 14.9 | 15.3 + 14.9 |
| `figlet` | 13 | 13 | 18.9 | 164.8 | 14.6 | 18.9 + 14.6 |
| `openssl@3` | 5 | 1 | 20.3 | 33.6 | 17.7 | 20.3 + 17.7 |
| `wget` | 5 | 1 | 58.1 | 70.7 | 22.6 | 58.1 + 22.6 |
| `git` | 5 | 1 | 88.4 | 100.9 | 20.6 | 88.4 + 20.6 |
| `python@3.14` | 5 | 1 | 108.0 | 122.4 | 35.0 | 108.0 + 35.0 |
| `node` | 5 | 1 | 151.1 | 163.7 | 40.3 | 151.1 + 40.3 |
| `ffmpeg-full` | 5 | 1 | 631.4 | 648.1 | 127.9 | 631.4 + 127.9 |

`brew install ffmpeg-full` needs 103 packages: 682 bottle tags, 260
distinct bundles and 228 MB of bottles for this machine. Its manifests
total 4.5 MB today, 7.7 MB under A, about 2.0 MB under C and 6.5 MB under
E, which also makes 103 more requests. Bundles for the 95 packages not
named above are modelled at 10.9 KB plus 195 bytes per extra subject,
which was 3% low on average against ten exact bundles.

The whole download flow was timed against GitHub Packages as the download
queue runs it: every manifest first, then every bottle, each request its
own `curl` process on a pool of twice the core count, with E's
per-platform manifest queued on the same pool beside its bottle. C was
not part of this run. Files that do not exist yet were
stood in for by real manifests of the nearest size. Medians:

| Workload | Pool | Today | A | E |
|---|---|---|---|---|
| `hello` alone, 55 KB (25 runs) | n/a | 0.52 s | +16 ms | +0 ms |
| `wget` alone, 1.6 MB (25 runs) | n/a | 0.62 s | +8 ms | +4 ms |
| 30 smallest bottles of the chain, 4 MB (9 runs) | 36 | 0.74 s | +0.12 s | +0.26 s |
| Same | 16 | 1.19 s | +0.07 s | +0.49 s |
| 70 smallest bottles, 31 MB (5 runs) | 36 | 1.48 s | +0.05 s | +0.39 s |
| All 103, 228 MB (3 runs) | 36 | 4.27 s | +0.49 s | +0.14 s |

For one package E is free, as its extra request overlaps the bottle
download. For many packages A is faster, because E's extra requests take
slots in the pool, and more so on a machine with fewer cores. The full
chain is within noise: two identical bottle phases differed by 0.3 s. On
a slow connection A's extra bytes count for more: the chain's 1.2 MB
difference is half a second at 20 Mbit/s. A real
`brew fetch --force` of the same 103 packages took 65 to 104 s, so either
option is under 1% of the command.

Only the official client matters, and not older versions of it once a
stable tag supports the new layout. That changes C. The per-platform
manifest already carries every annotation the client reads from the index,
with identical values, because `GitHubPackages#upload_bottle` writes them
to both: 83% of the chain's platform manifest bytes are such copies. So a
client that knows its platform manifest's digest can skip the index and
fetch that one file: its own tab and its own bundle. That is C. E keeps
the index: the client fetches it as today, then its per-platform manifest
for the bundle, beside the bottle download.

A random sample of 420 packages, as fetched by a client on
`arm64_golden_gate`, split by how many bundles a package's bottles have.
Timings are the whole download, every manifest and then every bottle, for
30 packages of each group and for one package of median size, each request
its own `curl` process. Medians of 12 runs of each manifest phase, 7 of
each bottle phase and 15 for one package.

Normal, 1 to 4 bundles (84% of packages, median bottle 1.8 MB):

| | Today | A | C | E |
|---|---|---|---|---|
| Manifest requests per package | 1 | 1 | 1 | 2 |
| Manifest download per package, median | 18.1 KB | 41.3 KB | 16.5 KB | 33.2 KB |
| All manifest bytes against today | | +25% | -52% | +48% |
| Change as a share of manifest plus bottle, median | | +0.8% | 0% | +1.2% |
| 30 packages, pool of 36 | 0.95 s | -7 ms | -71 ms | +64 ms |
| 30 packages, pool of 16 | 1.22 s | +9 ms | -63 ms | +421 ms |
| One package alone | 0.55 s | +8 ms | -10 ms | -8 ms |

Many, 5 or more bundles (16%, median bottle 146 KB):

| | Today | A | C | E |
|---|---|---|---|---|
| Manifest requests per package | 1 | 1 | 1 | 2 |
| Manifest download per package, median | 18.7 KB | 165.0 KB | 14.5 KB | 33.1 KB |
| All manifest bytes against today | | +564% | -27% | +73% |
| Change as a share of manifest plus bottle, median | | +84% | -2.5% | +9.0% |
| 30 packages, pool of 36 | 0.75 s | +132 ms | -12 ms | +155 ms |
| 30 packages, pool of 16 | 1.21 s | +174 ms | -16 ms | +376 ms |
| One package alone | 0.51 s | +23 ms | -14 ms | -21 ms |

Single runs of a phase varied by up to a factor of two, so differences
under about 0.1 s for 30 packages are noise. Against a real
`brew fetch --force hello` at 0.65 s, one package alone is within 4% for
every option. `brew install` could not be run in the measuring sandbox;
it adds pouring, so shares of a whole install are smaller still.

- C is smaller and no slower than today for both groups.
- A matches today for the 84% and costs 0.13 to 0.17 s per 30 packages of
  the 16%, whose manifests grow ninefold because every bottle has its own
  bundle. Across the catalogue it adds a mean 37 KB per package.
- E costs nothing for one package, as its second request overlaps the
  bottle, and 0.06 to 0.42 s per 30 packages, more on a smaller pool, as
  those requests take slots beside the bottles.
- A variant of E was measured and rejected: moving the tabs out of the
  index, so that it shrinks to a median 3.7 KB, cuts E to 20.3 and
  24.4 KB per package, but the tab then needs two requests one after the
  other. One package alone took 0.18 s longer (+33%) and 30 packages were
  no faster than E.

What each would cost to build:

- A: one annotation written into the image index by
  `GitHubPackages#upload_bottle` and read from the index the client
  already fetches.
- E: the bundle written into the per-platform manifest by
  `GitHubPackages#upload_bottle`, a second manifest download per bottle
  and, for every bottle already published, a new per-platform manifest
  and a new index listing it.
- C: as E, with the second download only for clients that start from the
  block, plus the API generator deriving a per-platform digest from each
  pinned index, `Resource::BottleManifest` reading a per-platform
  manifest as well as an index and
  `brew info --github-packages-downloads` reading counts that move to the
  per-platform manifests.

C was chosen because it is the smallest and fastest for both groups, keeps
one digest per bottle block and stops the same attackers as A and E (see
the bottle manifest digest below). It costs the most code, with a second
client path for those that start from the block, and makes API generation
fetch indexes from the registry, as it already fetches the executables
database. A's single path and least code would have been paid for in
bytes, most of them in the 16%. E as the only mode was not worth its
extra request: it beats A only where bandwidth, not requests, is the
limit, at about 20 Mbit/s or less by arithmetic, not measured.

Rejected: bundles in the signed JSON API. They would need no GitHub
Packages request at all, but the per-platform file every default install
downloads (`api/internal/packages.<tag>.jws.json`: 8,558 bottled formulae,
16.0 MB, 3.8 MB as served with gzip) would grow to about 114 MB, 35 MB
gzipped, and is downloaded whole whenever it changes. Simulated on the
real file with ten distinct real bundles.

What GitHub Packages is known to support on 27 November 2026:

- JSON annotations of hundreds of KB in indexes and per-platform
  manifests, which the bundle annotation relies on: Homebrew's own
  manifests carry one of 646 KB today, three times the largest possible
  bundle.
- Fetching any manifest by digest, which the design relies on: checked
  for all 2,762 per-platform manifests of the 420 sampled packages and
  for 501 untagged versions of 11 more.
- Keeping manifests no tag reaches: all 97 superseded indexes of those 11
  packages are still served, the oldest replaced in April 2021.
- Not the native Referrers API, which returns 404 even for images that
  have referrers under the tag schema.
- GitHub documents a 10 GB layer limit and a ten minute upload timeout
  and nothing on manifest size; `GitHubPackages` already refuses indexes
  of 4 MB or more.

### Distribution contract

Fixed by PR 7 on 27 November 2026. PR 8 writes it, PR 12 reads it and
PR 16 documents it for mirror operators.

- The annotation key is `sh.brew.attestation`. Its value is one Sigstore
  bundle as JSON text, as `sh.brew.tab` holds its JSON: the bundle
  `actions/attest` or the backfill produced, whose own `mediaType` names
  its format.
- It is written to the `annotations` of the bottle's per-platform
  manifest only, never to the index or to the index's descriptor of that
  manifest. A manifest holds at most one bundle, which must verify for
  that manifest's bottle; a manifest without the key has no published
  bundle.
- Lookup with the API's `bottle_manifest_checksum`: request
  `manifests/sha256:<digest>`, require the body's SHA-256 to be that
  digest and its `sh.brew.bottle.digest` and
  `org.opencontainers.image.ref.name` to name the bottle, then read the
  key.
- Lookup with a bottle block's `manifest_sha256`: request and check the
  index likewise, take the descriptor whose annotations name the bottle,
  then request and check the manifest with that descriptor's `digest`.
- Lookup with neither digest: request the index by its tag
  `<version>[-<rebuild>]` and continue from its descriptor.
- Every request sends an `Accept` header naming exactly what it expects,
  `application/vnd.oci.image.index.v1+json` or
  `application/vnd.oci.image.manifest.v1+json`: GitHub Packages answers
  anything else with 404.
- Every manifest stays under 4 MB, the limit `GitHubPackages` already
  applies to an index. The largest served today are 1.18 MB for an index
  and 724 KB for a per-platform manifest; a bundle adds from 11 KB to
  about 210 KB.
- A mirror must serve both kinds of manifest by digest, byte for byte, as
  three public pull-through proxies of `ghcr.io` do. A mirror that only
  has manifests by tag is passed over for GitHub Packages, as it is today
  for every bottle with a pinned digest.
- GitHub Packages counts each manifest `GET` once against the version
  served, tagged or not, and the package overview that
  `brew info --github-packages-downloads` reads sums every version. An
  API install swaps one index request for one per-platform manifest
  request, so its share of the total is unchanged. From PR 12 a client
  that starts from a bottle block or a tag requests the index and then
  the manifest, so on a cache miss it is counted twice where it is
  counted once today and the total grows faster for those clients. How
  many they are is not known. One sample: 15% of `ca-certificates`
  requests still went to its index in the week measured, from these
  clients and from those too old to request a per-platform manifest at
  all. Other formulae and later client populations will differ.
- That extra count is not mitigated. It is the one request design
  decision 4 accepts for these clients, removing it means carrying
  bundles in the index, which option A was rejected for, and the total
  counts requests, not installs. Nor is any of these a count of bottles
  fetched: a per-platform manifest's version counts requests for that
  manifest, which the catalogue sweep of PR 17 makes without fetching a
  bottle and older clients never make when they do fetch one.

## Performance targets and rollout gates

Proposed numbers, to be agreed in review of this plan (PR 1). Benchmarks use
`brew benchmark` at the default download concurrency on a GitHub-hosted
runner and one residential connection.

| Target | Value |
|---|---|
| Requests on a valid cache hit | 0, required |
| Extra requests per bottle on a cache miss | 0 from the API, 1 from a bottle block |
| Manifest bytes downloaded, API install | fewer than today |
| Verification CPU per distinct bundle | at most 5 ms |
| Verifier load, once per process and never at startup | at most 100 ms |
| Mean added wall-clock, cold `brew install hello` | at most 50 ms, ideally within noise |
| Mean added wall-clock, cold 20-bottle install | no more than for one bottle |
| Mean added wall-clock, cached bottle and bundle | at most 10 ms |
| Commands that pour no bottles | no measurable change |

| Stage | Gate to enter it |
|---|---|
| Opt-in (week 10) | PRs 2 to 17 in a stable tag; every tamper and outage test passes; targets above met |
| Developers (week 11) | Catalogue sweep: 100% of current bottles of formulae that are not disabled have manifest digests in the formula and the API and, if any system needs an attestation to install them (decision 14), a retrievable, valid bundle on two consecutive days; no false rejection in Homebrew/brew or Homebrew/core CI for seven days |
| Unstable (week 12) | Same, plus no unresolved developer report and first-attempt bundle retrieval at least as reliable as bottle retrieval |
| Stable (week 13) | Same over the unstable stage, plus offline reinstall from cache verified, trusted root canary green and mirrors documented |

The unstable stage starts when the pull request for PRs 19 and 20 is
merged and the stable stage with the first stable tag after it, which
is cut seven days later at the earliest.

## Plan

| PR | Repository | Week | Summary |
|---|---|---|---|
| 1 | brew | 1 | This plan: threat model, policy, targets, gates and risks |
| 2 | brew | 1 to 2 | Done: `manifest_sha256` in `bottle do`, checked when present |
| 3 | brew, formulae.brew.sh | 2 to 3 | Done: `bottle_manifest_checksum` in the API, fetched directly when present |
| 4 | brew | 2 | Done: Homebrew's verifier replaces the vendored Sigstore dependencies |
| 5 | brew | 2 | Done: `Attestation.verify_bundle`, offline, against a pinned trusted root |
| 6 | brew | 3 | Done: trust policy enforced, listed bundles verified in Ruby |
| 7 | brew | 4 to 5 | Done: format contract; publishing itself made the push checks |
| 8 | brew | 6 | Done: `brew pr-upload --attestation-bundle` publishes bundles |
| 9 | brew | 3 | Done: `brew pr-upload` writes the manifest digest at upload |
| 10 | homebrew-core | 6 | Done: bundles passed to `brew pr-upload` |
| 11 | brew, homebrew-core | 6 | Done: catalogue mirrored by 12 December 2026 and `brew mirror-attestations` removed; digest required by `brew audit` and `brew generate-internal-api` |
| 12 | brew | 7 | Done: published bundles retrieved and verified through the download queue; `Attestation.prefetch` call sites left to PR 13 |
| 13 | brew | 7 | Done: the `gh`, token and API paths removed, merged once the mirror reported full coverage |
| 14 | brew | 8 | Done: a cached bottle is verified offline from its cached manifests, which `brew cleanup` removes with it |
| 15 | brew | 7 to 8 | Done: a daily workflow authenticates the trusted root over TUF and verifies the newest bottles with `main` and the latest stable tag; rotation policy documented |
| 16 | brew | 9 | Done: failure injection specs, `brew verify` from manifests alone, failure messages that say what to do and docs |
| 17 | brew, homebrew-core | 9 | Done: `brew verify --tap` sweeps every bottle of a tap and checks the API's digests; a daily Homebrew/core workflow runs it |
| 18 | brew | 11 | Done: `HOMEBREW_DEVELOPER` implies verification |
| 19 | brew | 12 | Done, as one pull request with PR 20: on by default, which merging to `main` brings to unstable users |
| 20 | brew | 13 | Done with PR 19: the first stable tag that contains it brings it to everyone |
| 21 | brew | stretch | Done: tap policy, `brew pr-upload` verifies under it, `brew tap-new` workflows attest before uploading |
| 22 | brew | stretch | Verify third-party tap bottles |

Adjacent PRs may merge where that keeps a change coherent. Week 10 ships no
new code: it tags a stable release and reviews the opt-in gate. PRs 21 and
22 are a stretch goal: they follow the stable stage if time remains and
nothing else depends on them.

### Manifest digests and verifier (weeks 1 to 3)

1. **This plan.** Review agrees the threat model, expected claims,
   performance targets, rollout gates and risk register.
2. **Manifest digest in `bottle do`.** Done: `manifest_sha256` holds the
   SHA-256 of the bottle's image index, one per bottle block. When it is
   present, `Bottle#github_packages_manifest_resource` fetches the index
   by that digest instead of by tag, `Resource::BottleManifest` checks the
   bytes and `Formula#bottle_hash` carries it for the API generator.
   `brew bottle --merge --write` drops it, as a changed block makes it
   stale, and PR 9 writes the new one. It must be in a stable release
   before homebrew/core uses it and may be absent until PR 11 requires it.
   It has been in stable releases since 7.0.14; older versions cannot read
   a formula that has one from the tap, which is accepted. Homebrew/core
   gets it in three ways. On 20 November 2026 the ten most installed
   formulae were pinned by hand, from the index each tag pointed to and
   only where that index listed every bottle checksum in the block. From
   PR 9 every newly bottled formula is pinned, which had reached 804 of
   8,574 `arm64_tahoe` bottles by 27 November 2026. The same pass has
   since pinned the rest, after a trial run completed for 8,726 of 8,735
   formulae; none of this checks attestations, which PR 11 does.
   The trial found four disabled formulae with no index for their version
   (`freeling`, `promtail`, `pypy3.10` and `vineyard`): each one's version
   or revision changed after its last bottle, which CI does not rebuild
   for a disabled formula. Their bottle blocks are removed and
   `brew audit` now requires a disabled formula to drop its bottle block
   when its version or revision changes. It runs in the tap syntax job,
   without `--git`. The five `portable-*` formulae have no bottle block.
3. **Per-platform manifest digest in the API.** Done: for every
   formula whose bottle block has a digest, `brew generate-internal-api`
   fetches the index by that digest through the download queue and writes
   the digest of each bottle's own manifest, as `bottle_manifest_checksum`
   beside `bottle_checksum`, in that platform's file. A missing or
   mismatched index fails the run. When the field is present,
   `Bottle#github_packages_manifest_resource` fetches that manifest by
   digest in place of the index and `Resource::BottleManifest` checks the
   bytes and that the manifest names the expected bottle. Older clients
   drop the field. Bottles for several tags can share a checksum, as 11%
   of `arm64_sequoia` bottles do, but each tag has its own manifest and a
   client accepts only that one, so the generator picks a manifest by its
   name as well as its bottle checksum. The formulae.brew.sh workflow keeps
   `HOMEBREW_CACHE/downloads/*.bottle_manifest.json` in the Actions cache
   between runs, so a run fetches only new indexes. Measured on
   20 November 2026 from a developer machine against a Homebrew/core tree
   with every block pinned, with the runner's six parallel downloads:
   `brew generate-internal-api` took 528 seconds when it had to fetch all
   8,726 indexes (505 MB, 56 MB compressed) and 88 seconds with them
   cached. Twelve parallel downloads fetch about 40% faster and 36 no
   faster than that. The cache starts afresh each month to drop superseded
   indexes and is not trusted: a restored index is checked against its
   digest like a fetched one.
4. **Replace the vendored verifier.** Done: Homebrew's verifier supersedes
   `sigstore` and its five `protobug*` dependencies. Their vendored code,
   Bundler entries, type definitions and special loading setup are removed.
   Ruby's standard library and OpenSSL supply the remaining dependencies.
   It uses `pack` and `unpack1` in place of the `base64` gem, which
   portable Ruby does not ship, so it loads without developer gems.
5. **Verify bundles in Ruby.** Done: `Attestation.verify_bundle` takes
   bundle JSON, a bottle SHA-256 and the signing repository, and returns
   the verified statement and signing time in the shape of a
   `gh attestation verify` result, so PR 6 could swap it in. Anything else
   raises `InvalidAttestationError`.
   Unexpected exceptions are reported by class alone, without their message
   or cause, which can contain signature bytes. Only the exact Rekor v1
   DSSE form in the four signer fixtures is accepted. Verification uses the
   trusted root pinned in `attestation/trusted_root.json`, served by
   Sigstore's TUF repository on 14 November 2026 (SHA-256 `6494e21e...`).
   The attestation examples include all four signers with sockets
   blocked and tamper checks for every verification stage. Mutation checks
   prove rejection depends on each check; public-path examples also fail
   when the SCT, DSSE or log-body check is omitted. All JSON decoding
   rejects duplicate keys and requires JSON 2.19.2 or newer before parsing,
   avoiding CVE-2026-33210 in the older duplicate-key error handling.
   Every fatal message
   from `Utils::Attestation.check_attestation` now names
   `HOMEBREW_NO_VERIFY_ATTESTATIONS` once. Every path already honours
   the opt-out through `EnvConfig.verify_attestations?`.
6. **Enforce the trust policy.** Done: `Verifier::POLICIES` holds the
   expected claims table for Homebrew/homebrew-core and the backfill
   repository, and `verify_bundle` takes the signing repository and
   rejects any other. The certificate must name the repository, its
   numeric ID and its owner's, a GitHub-hosted runner, an allow-listed
   workflow and one of the policy's refs, each with the last signing time
   it is valid for; the statement must carry a SLSA provenance v1
   predicate. `check_attestation` requires the file to match the formula
   checksum and verifies bundles already in hand (`prefetched_bundles`)
   with `verify_bundle` instead of `gh --bundle`, accepting any listed
   bundle that verifies. The checks are a superset of `gh --repo`'s, so no
   release accepts a bundle that it rejects; `gh` stays for the online
   lookup, and as the retry for a bundle the Ruby policy rejects, until
   PR 13. Specs use real bundles from every signer and ref, and cover a
   bundle for another bottle, another platform, another rebuild or an
   older version of the same formula, a fork, another branch or workflow
   of Homebrew/homebrew-core, a pull request ref, a self-hosted runner, a
   wrong issuer, a renamed repository with a different ID, a bundle signed
   after its ref's cutoff and the `:all` naming rule. Mutation checks
   prove rejection depends on each new check.
   Portable Ruby 4.0.10 bundles JSON 3.1.0, so default installations meet
   the verifier's minimum. The version guard, `MINIMUM_JSON_VERSION` and
   the version-gating tests stay for now: on Linux an installation with no
   portable Ruby runs a system Ruby 4.0 where there is one
   (`utils/ruby.sh`), with whatever JSON that Ruby bundles, which was
   2.18.0 for portable Ruby 4.0.9.
   TODO: remove them once `brew` cannot verify with a Ruby whose JSON is
   older than 2.19.2, e.g. by requiring portable Ruby to verify. Keep
   explicit duplicate-key rejection and its regression tests.

### Distribution (weeks 4 to 6)

7. **Distribution experiment and format contract.** Done. Everything
   that could be checked without a token is recorded above: the contract
   (annotation key, lookup algorithm and limits), serving by digest,
   retention of superseded indexes, what `--keep-old` rewrites change,
   what released clients read, download counting, proxies and manifest
   sizes. The push checks planned for a scratch GitHub Packages namespace
   were overtaken by publishing itself: PRs 8 and 10 push a per-platform
   manifest carrying a bundle and the index that lists it through the
   existing `skopeo` flow, PR 11 rewrote the manifests of bottles whose
   blobs were already uploaded and installs verify what the registry
   serves. A fetch by digest through an Artifactory-style
   `HOMEBREW_ARTIFACT_DOMAIN` proxy was not tried. No production code.
8. **Publish bundles from `brew pr-upload`.** Done:
   `brew pr-upload --attestation-bundle=<file>` takes the JSON Lines file
   that the `bundle-path` output of `actions/attest` names. For every
   bottle it builds into an image, `GitHubPackages#upload_bottles` takes
   the first bundle that `Attestation.verify_bottle_bundles` accepts,
   which is the check `Attestation.check_attestation` makes of a listed
   bundle on install: the trust policy of the formula's tap, the bottle's
   SHA-256 and a subject naming the bottle. It writes that bundle as given
   as the `sh.brew.attestation` annotation on the bottle's per-platform
   manifest only, not on the index entry that otherwise repeats the same
   annotations, as the distribution contract sets out. A bottle with no
   valid bundle fails the upload before anything is committed or pushed,
   as does a per-platform manifest of 4 MB or more, the limit for an
   index. `--keep-old` leaves the manifests of the bottles it keeps
   untouched and asks no bundle of them, and `--dry-run` verifies and
   builds as usual and prints the `skopeo` commands instead of running
   them. A spec validates the generated manifests against the OCI schemas
   `load_schemas!` fetches. Only Homebrew/core has a trust policy, so
   every other tap's bundles fail the upload until PR 21 adds a tap's own,
   and bottles for GitHub Releases cannot carry one. Homebrew/core's
   policy now names `create-replacement-pr.yml` too: it has signed the
   bottles it uploads since May 2024, from the same repository, branch and
   hosted runners as the other three, and its upload would otherwise fail
   for want of a valid bundle. A spec verifies a real bundle of its own.
   Manifest sizes are now recorded in bytes, not characters:
   `actions/attest` writes the dash that opens a checkpoint signature line
   unescaped, so the index would otherwise list a manifest holding its
   bundle as two bytes shorter than it is.
9. **Write the manifest digest at upload.** Done, ahead of its week so
   that Homebrew/core's pinned blocks grow with every publish. For bottles
   uploaded to GitHub Packages `brew pr-upload` has
   `brew bottle --merge --write` write the block without committing,
   builds every image, writes each index digest into its block as
   `manifest_sha256`, commits and only then uploads the images it built,
   so the block carries the digest of the index pushed, including under
   `--keep-old`. The index can only be built after the merge, which may
   fold identical bottles into an `all` bottle. It does so for every tap,
   with or without bundles, so manifests are pinned whether or not a tap
   attests. With `--upload-only` the committed block is left alone and the
   upload is refused if it pins another index. Specs cover the pinned
   block, the commit and that the digest is that of the index built.
10. **Pass bundles to `brew pr-upload`** in the four Homebrew/core signing
    workflows by giving the attest step an ID and passing its `bundle-path`
    output. It can only merge once the runners' `brew`
    (`ghcr.io/homebrew/brew:main`) has PR 8: an older one rejects
    `--attestation-bundle` and one with the trust policy of PR 6 rejects
    the bundles of `create-replacement-pr.yml`, either of which fails the
    upload.

    From then on a bundle the verifier rejects stops publishing and not
    installs, as design decision 6 intends. The cause is a stale trusted
    root, which PR 15's refresh watches for from week 7, or a new bundle
    form. Reverting this commit resumes publishing, and PR 11's mirror
    publishes the bundles of the bottles uploaded meanwhile.

    A new form can only come from a new `actions/attest`: Homebrew/core
    pins it by commit (v4.2.2) and it hard-codes Rekor v1 for public
    repositories. Pull request CI signs nothing, so Dependabot's grouped
    weekly update is not merged as it is when it changes that pin. The
    pin is first changed in `dispatch-rebottle.yml` alone and that
    workflow run once with upload enabled, whose `brew pr-upload` verifies
    the new bundle before it uploads or commits anything. If the bundle is
    accepted the other three pins follow. If it is rejected that one pin
    is reverted, the other three workflows having never stopped, and the
    update waits for a `brew` that verifies the new form, with the
    rejected bundle as its fixture (design decision 1). That `brew` has to
    be in `ghcr.io/homebrew/brew:main` and in a stable tag for the week
    item 15 sets, as an older client rejects the new form. `docs/BrewTestBot-For-Maintainers.md` and
    `docs/Common-Issues-for-Maintainers.md` give maintainers the steps.
11. **Mirror existing attestations.** Done, and removed again: what
    follows describes the command and workflow as they ran.
    `brew mirror-attestations [--dry-run] [<formula> ...]` walks every
    current Homebrew/core bottle, or those of the formulae named, from the
    tap. For each formula it reads the index its bottle block pins and
    each bottle's own manifest, which downloads no bottle, and leaves alone
    a bottle whose published bundle verifies. It lists the rest with
    `bulk_list_bundles` for Homebrew and then the backfill, as a bundle
    listed for Homebrew may be one no policy accepts, e.g. of another of
    its repositories, with bounded retries, back-off and rate-limit
    handling, and verifies each under the client policy with
    `Attestation.verify_core_bottle_bundles`. GitHub answers 404 if an
    organisation has an attestation of none of the bottles asked for, e.g.
    the backfill's of bottles that are all newer than it, which is taken as
    none listed. It also lists only the newest 100 or so matches of a
    request and gives no cursor for the rest, in a `Link` header or a
    `page_info`. `bulk_list_bundles` therefore asks for 32 bottles at a
    time, about 3,000 requests for the catalogue, and lists each half
    again if more than half a page comes back. The first run over the
    whole catalogue asked for the 200 or so bottles of 32 formulae at once:
    it reported a third of the 4,702 bottles it reached as having no
    attestation, which those sampled had, and then stopped on a 404.
    GitHub lists an attestation
    of several bottles for one of them alone, so `bulk_list_bundles`
    returns a bundle for each requested bottle its statement names.
    `GitHubPackages#add_attestations` then pushes a new per-platform
    manifest for each bottle, by digest, and last a new index by tag. It
    refuses to push unless the manifest differs from the published one in
    its bundle alone and the index in those manifests' digests and sizes
    alone, which it can only show for JSON that is written back byte for
    byte: true of the index and every manifest of 16 formulae sampled,
    back to 2021. It also refuses a manifest that already has another
    bundle, one of 4 MB or more and a tag that no longer has the index the
    block pins, then reads the tag back. The registry API has no
    conditional replacement of a tag, so an upload with `--keep-old` that
    moves the tag between that check and the push is overwritten, as one
    of two such uploads is today. Both bottle commits then change
    `manifest_sha256` and conflict, and a later run fails the formula if
    its block pins another index than its tag has. Installs from a pinned
    block are unaffected, as the upload's index is still on GitHub
    Packages by the digest its commit pins, and only a client that
    resolves the tag misses the new bottle. To recover, merge the upload's
    commit and not the mirror's, copy that index back to the tag by digest
    (e.g. `skopeo copy --all --preserve-digests`, not yet exercised) and
    mirror the formula again. The command replaces
    the block's `manifest_sha256` and commits each formula as a bottle
    update. A
    pinned block fetches its index by digest, so installs are unaffected
    between the push and the merge of that commit, while the superseded
    index stays an untagged version. A rerun picks the same bundle, builds
    the same index and, finding the tag already has it, only pins it. It
    is given every valid bundle of a bottle and keeps whichever an
    interrupted run already published, so a listing that has since gained
    or reordered bundles cannot leave the tag with an index that no run
    builds again. A tag that has the pinned index but for such bundles is
    still replaced, so a bottle whose bundle is only listed since is added
    to it. The listing still has to return that bundle: if it no
    longer does, the formula fails until the tag is copied back to the
    index the block pins, as above. Only the pin the run read is
    replaced, so a block that e.g. a version bump has changed since is not
    given the index of the bottles it had before. A pin
    that is not committed, e.g. as the run was cancelled, is taken back
    out of the block, as a rerun
    only pins for a block that does not yet name the new index. A
    formula that fails is reported and fails the run once the rest are
    done, and a bottle whose attestation was published before its pin
    failed is counted as published but not pinned and not as covered, as
    an install reads the index the block pins. A dry run counts a bottle whose attestation
    it would publish as not yet published, so the coverage it reports is
    what GitHub Packages has. Coverage, bottles with no valid attestation
    by filename if their system is still built for (decision 14) and a
    census (signer identities, bundle formats, log entry kinds and bundle
    sizes) go to standard output and the job summary, which says so if
    the run stopped before it had counted every formula. Now that every
    Homebrew/core bottle block is pinned (8,748 at `9dd39e30062`),
    `brew audit` requires the digest in Homebrew/core bottle blocks and
    `brew generate-internal-api` fails on a Homebrew/core bottle without
    one. `brew pr-upload --warn-on-upload-failure` therefore pins the index
    it finds for an image that is already uploaded, if that lists every
    bottle of the block, which it used to commit unpinned when retrying a
    publish that stopped halfway.

    Before the workflow existed, dry runs for `hello`,
    `figlet`, `ca-certificates` and `cowsay` against production verified
    homebrew-core and backfill bundles for all 21 bottles and built
    manifests that add only the bundle, with bundles listed one digest at
    a time anonymously in place of `bulk-list`. A maintainer's dry run
    with a token over six formulae then listed in bulk and found 13 of 32
    bottles without a bundle, which is how the listing of an attestation
    for one bottle alone came to light. The workflow's first publishing
    run, on 6 December 2026, mirrored the 20 bottles of `hello`, `figlet`
    and `cowsay`. GitHub Packages then had the manifests and indexes the
    dry run had built, digest for digest, and every published bundle
    verified. A second run that day did the same for the one bottle of
    `ca-certificates`.
    A bottle
    whose attestations GitHub lists without a bundle of their own is
    reported as having none.

    `mirror-attestations.yml` in Homebrew/core runs the command on
    `workflow_dispatch` and a schedule and opens a pull request with the
    commits. Only a dispatched
    run publishes, starting with a handful of formulae: publishing moves
    tags and opens a pull request of bottle commits, so someone watching
    starts it and not the schedule, which would otherwise mirror the whole
    catalogue the Monday after the workflow merged. Scheduled runs are dry
    runs: they give the coverage figure PR 13 waits for and name the
    bottles still to mirror or rebottle, e.g. those a `--keep-old` upload
    kept. They are weekly, as reading every bottle's manifest counts as a
    download of each. Bottles with no valid attestation, e.g. any
    published between the backfill cutoff and the first signed publish, are
    rebottled until the list names only bottles of disabled formulae,
    which `brew install` refuses unless forced. The backfill also has
    nothing for
    some older ones, e.g. every bottle of `abcde` and `cabocha` from before
    its cutoff. Those for systems no longer built for are counted, not
    listed, and stay as they are (decision 14). A formula that has one
    for a system still built for, e.g. `cabocha`'s for `x86_64_linux`, is
    rebottled whole with `dispatch-rebottle.yml`. That builds for the
    systems still built for alone, so the formula loses its bottles for
    the others: decided on 6 December 2026 over replacing the one bottle,
    which no workflow can do.
    The first dry run over the whole catalogue, that day, found 365 of
    52,943 current bottles with no valid attestation: 56 that the verifier
    wrongly rejected (decision 1), 278 for systems no longer built for and
    31 for `x86_64_linux`, one each of 26 formulae to rebottle, `cabocha`
    the first, and of five disabled formulae.

    The rest of the catalogue was mirrored from 10 to 12 December 2026 in
    dispatched runs, each of parallel jobs that opened a pull request for
    up to 10 GB or 1,000 bottles, which is what the merge queue can fetch
    and a job can publish. Two formulae needed naming: bottles of `felinks`
    and `mq` were uploaded before PR 10 merged and committed after it, so
    their pins had changed without a bundle. The last dry run over the
    whole catalogue, on 12 December 2026, found a valid attestation
    published for 52,502 of 52,639 current bottles. The others are 134 for
    systems no longer built for and one each for `x86_64_linux` of the
    disabled formulae `ekg2`, `tcc` and `yamcha`.

    The command is a migration, not a permanent part of `brew`, so it is
    hidden from the manpage. It is a `brew` command and not a script in
    Homebrew/core because what it publishes has to be chosen by the
    verifier an install runs and serialised as `brew pr-upload` serialises
    a manifest, and because code that writes to the production registry
    should have specs. Since PR 10 merged every new bottle is uploaded
    with its bundle, and `--keep-old` keeps the manifests of the bottles it
    keeps, so nothing was left for it to publish after that dry run. The
    command, `GitHubPackages#add_attestations` with the helpers only it
    used, `Attestation.bulk_list_bundles`, `mirror-attestations.yml` and
    the steps in `docs/Common-Issues-for-Maintainers.md` that published
    without a bundle and mirrored it afterwards were then removed. Nothing
    reports coverage until PR 17 does.

### Client (weeks 7 to 9)

12. **Retrieve and verify through the download queue.** Done.
    `Resource::BottleManifest#attestation_bundle` exposes the bottle's
    bundle from its per-platform manifest. A client that fetched that
    manifest directly (PR 3) already has it. One that started from the
    index fetches the per-platform manifest the index lists beside the
    bottle, checked against the listed digest, using
    `CurlGitHubPackagesDownloadStrategy`, so anonymous access,
    `HOMEBREW_ARTIFACT_DOMAIN` rewriting and the GitHub Packages fallback
    for legacy mirrors behave as they do for manifests. In
    `DownloadQueue`, verification is a future joined on bottle and
    manifest, replacing the inline `check_bottle_attestation` call and
    shown as the bottle's `:verifying` phase; staging chains on it, so
    nothing is extracted before the bottle is verified. Verified bundles
    are memoised by digest and trust policy for the process, and the
    bottle's own digest is still checked against the statement each time.
    A published bundle is verified with no credentials, `gh` or request
    and its rejection is final: publishing verified it with the same
    code, so no lookup could replace it. A manifest that does not match
    its digest fails the install and names the manifest. Until PR 13, a
    bottle with no published bundle falls back to the `gh` path.

    The `Attestation.prefetch` call sites stay until PR 13, against the
    first draft of this item. A sample of 256 bottled formulae on
    11 December 2026 found a published bundle for 36 on
    `arm64_golden_gate`.
    Without the bulk listing every other bottle would cost an opted-in
    user a `gh` process again, which decision 9 rules out. A user with
    credentials therefore still makes the listing request, also for
    bottles whose published bundle makes it redundant: the manifests
    that would say so are not downloaded when the plan is listed.

    `brew cleanup` keeps only the downloads a cache symlink names and
    an index is named `<name>_bottle_manifest--<version>`, so the
    manifest it lists is named
    `<name>_bottle_manifest--<tag>--<version>`. Under one name each
    cleanup deleted whichever of the two was fetched first and a client
    that starts from a bottle block fetched it again. Cleanup reads the
    longer name as it does the index's, so it still removes the
    manifests of superseded versions. A manifest the JSON API names
    keeps the shorter name.

    `brew info --github-packages-downloads` needs no change: PR 7 found
    that the package overview it reads already sums per-platform
    manifests, and the distribution contract records the second count a
    client that starts from a bottle block then adds. The commit message
    summarises cold and warm `brew benchmark --exec` runs for one bottle
    and for a batch of twenty, unverified and verified through the
    direct manifest fetch of PR 3 and through the index fetch. A real
    `brew install hello` with `HOMEBREW_VERIFY_ATTESTATIONS` set and no
    GitHub credentials verified and poured.
13. **Remove the `gh`, token and API paths.** Done, and merged only
    once the mirror reported full coverage: from here a Homebrew/core
    bottle published without a bundle fails to install wherever
    verification is on and decision 14 does not excuse it, so merging
    earlier would have failed most installs in Homebrew/brew CI and
    `brew test-bot --only-formulae`. Gone are `gh_executable`,
    `sort_formulae_for_install` and its three callers,
    `prepare_attestation_verification!`, `prefetch`, its call sites and
    its helpers, `check_attestation` and `check_core_attestation`, the
    `Gh*` and rate-limit errors and their messages, the `gh` exemptions
    in `FormulaInstaller` and test-bot and the retry loop (network
    retries belong to `RetryableDownload`; an invalid bundle is
    deterministic). `check_formula_attestation` verifies the published
    bundle of a Homebrew/core bottle and nothing else. `brew verify`
    fetches the bottle's manifests itself and no longer needs `gh`. The
    `HOMEBREW_VERIFY_ATTESTATIONS` description, the manpage, the
    completions and the security documentation no longer mention `gh`.
    This also ends the `gh` check of third-party tap bottles for
    users who opted in: they are not verified again until PR 22.
    `portable_formula!` in test-bot no longer turns verification off
    for portable builds. It did so first for `glibc@2.13` and then for
    old macOS, which cannot run `gh`. A portable build pours
    `ca-certificates` on old macOS and, on Linux, `linux-headers@4.4`
    with `glibc@2.17` (arm64) or `glibc@2.13` (x86_64). On
    11 December 2026 each verified from its published bundle:
    `glibc@2.13` since its rebottle the day before and
    `linux-headers@4.4` since the mirror published its two that day.
    No portable build was run on old macOS or in the Linux containers
    before merging.
14. **Offline cache.** Done. The cached manifests are the bundle cache,
    and PR 12 had already made them one. A manifest fetched by digest is
    cached under a name derived from that digest, so it is found with no
    request and cannot go stale: by the API's digest or, for a client
    that starts from a bottle block, through the cached index that the
    block's digest identifies. `curl` writes it beside the cache entry
    and it is renamed into place. Every read checks the bytes against
    the digest before parsing them and every `brew` process verifies the
    bundle again. An entry that does not match is deleted and fetched
    again, as often as any download is retried, and the install fails if
    that does not give a valid one. Nothing records that a bottle has no
    bundle: only a manifest with another digest can add one, which is
    another cache entry.

    What was missing was the proof and `brew cleanup`. Specs drive the
    download queue with a real bottle and real manifests holding a real
    bundle while every download fails, from the API's digest and from a
    bottle block's. Both verify, a cached bundle that attests another
    bottle is rejected on either path and a modified manifest is deleted
    and fails its bottle. The fixture bundle's bottle is not in the
    repository, so its cached state is stubbed and no spec pours it. On
    14 December 2026 `brew reinstall hello` with
    `HOMEBREW_VERIFY_ATTESTATIONS` set verified and poured with every
    proxy variable pointing at a closed port, from the JSON API and from
    a tap checkout. With one byte appended to the cached manifest it
    deleted the manifest, failed to fetch another and left the installed
    keg alone. `brew benchmark --exec` over 20 such offline reinstalls
    from the JSON API gave 531.0 ± 28.4 ms unverified and 536.0 ± 14.4 ms
    verified, inside the 10 ms target for a cached bottle and bundle.

    `brew cleanup` already kept a bottle's manifests for as long as it
    kept the bottle, since PR 12 named the manifest an index lists apart
    from the index. It left them behind when it removed the bottle of a
    formula whose latest version is not installed, until they were 120
    days old. They now go with the bottle there too: with `--scrub` and
    once their version or rebuild is superseded, while one newer than
    the formula stays until the latest version is installed, as its
    bottle does. That exposed a bug
    which had no effect before: the check against installed versions
    stripped the rebuild from the manifest's version in place, so the
    comparison with the current bottle's version that follows it never
    matched. The manifest of a bottle fetched for another system
    (`brew fetch --bottle-tag`) still outlives that bottle until it is
    120 days old.

    Not done, against the first draft of this item: owner-only
    permissions. A manifest has the permissions of every other download.
    The cache is not trusted and every read is checked (decision 7), so
    stricter ones protect nothing, and a manifest that only its owner
    can read would break a cache that several users share while the
    bottle beside it stays readable.
15. **Trusted root updates.** The refresh is done, ahead of the rest:
    from PR 10 a stale root stops publishing and nothing else warned of
    a rotation. `sigstore-trusted-root.yml` in Homebrew/brew runs
    python-tuf, the reference TUF client, daily and on dispatch. A push
    that changes the workflow or the updater only runs that updater,
    and a run opens the pull request for an update that an earlier run
    pushed without opening one. It is
    for CI alone, separate from the installation verifier, which makes
    no request, and pinned with its dependencies by hash in
    `attestation/tuf/uv.lock`, as `formula-analytics` pins its own.
    `update_trusted_root.py` starts from the TUF root of trust pinned in
    `attestation/tuf/root.json`, follows the roots Sigstore has
    published since, each signed by the one before, and downloads
    `trusted_root.json` only with the hash their metadata signs. A
    change to either file is committed and opened as a pull request,
    whose CI verifies every fixture against the new root, and a
    scheduled run that fails opens an issue. The pinned TUF root is
    version 16, which expires on 22 April 2027 (SHA-256 `27aea7e3...`):
    byte for byte the one Sigstore's repository serves, the one
    python-tuf reaches from version 14 and the one sigstore-python 4.6.0
    ships on PyPI. Run by hand on 11 December 2026, the script returned
    the trusted root already pinned. Dependabot updates the client once
    Homebrew/.github, which `dependabot.yml` is synced from, lists
    `attestation/tuf` under its `uv` entry: a one-line change to its
    template written with this one.

    The canary and the rotation policy are done too. Two `canary` jobs
    of the same workflow run `brew verify` on the bottles of the
    Homebrew/core formulae that its ten newest commits changed: with the
    commit the workflow runs for and with the latest stable tag, which
    is what most users verify with. A rotation or a new bundle form
    shows first in whatever signed the newest bottles. The names come
    from GitHub's compare API and the bottles through the JSON API, as
    for a user. A formula with no bottle for the runner is skipped and a
    run that verifies none fails. A push that changes anything under
    `attestation/` now runs the workflow, so the pull request that
    updates the trusted root shows the newest bottles verifying against
    the new one. A scheduled failure opens an issue of its own. Run by
    hand on macOS on 14 December 2026, the same steps verified nine
    bottles and skipped `webkitgtk`, which has none for macOS. Both jobs
    passed on the first push of their branch the same day.
    `brew verify` only stopped needing `gh` and a token in PR 13, which
    no stable tag has yet (7.0.21 is the latest), so until the next tag
    the stable job verifies through `gh` and says nothing about the
    pinned root.

    `docs/Homebrew-brew-Maintainer-Guide.md` has the rotation policy:
    merge a trusted root update within a day, tag a stable release
    straight after and never edit the pinned files by hand. The lead
    time is a day: `brew` updates itself at most every 24 hours by
    default, so a stable tag has to carry what new bottles need for a
    day before they are published. Sigstore times its own rotations and
    documents no notice period, only that new keys are distributed
    before signers are directed to them, hence the urgency. In the
    pinned root Rekor v1 has had one key since 2021 and Fulcio and its
    certificate transparency log one each since 2022; Rekor v2 moves to
    a new log instance and key about every six months. Where Homebrew
    sets the date, the `actions/attest` update of item 10, the lead time
    is a week in a stable tag. Both lead times were agreed on
    15 December 2026.
16. **Failure injection, `brew verify`, diagnostics and docs.** Done.
    The specs run the download queue and the real verifier over a cache
    that holds a real bundle, with every download failing. A manifest
    that matches its digest is rejected when its bundle is replayed from
    another bottle, is not a Sigstore bundle or has been removed. A
    cached API manifest, index or listed manifest that does not match
    its digest is deleted and the install fails without another. A
    cached bottle whose bytes do not match its checksum is not verified.
    A registry that is down, times out or limits request rate for a
    manifest ends as a failed download that is neither verified nor
    staged: one code path, as `curl` reports all three alike. Nothing
    here is new behaviour. A manifest cannot be stale or replayed and
    still match its digest, so those cases are the mismatch above; an
    index fetched by tag can, which only a third-party tap has (item
    22). The verifier's own tamper specs came with PRs 4 to 6.

    `brew verify` no longer downloads bottles. It fetches the manifests
    an install would and verifies the bundle for the checksum in the
    formula, which is what a download is checked against anyway. On
    14 December 2026 `brew verify hello fzf mise pup` took 4.1 seconds
    from an empty cache, API download included, and left no bottle in
    the cache. `--force` fetches the manifests again. This is what lets
    the canary of item 15 and the sweep of item 17 run without
    downloading the catalogue.

    A rejected bottle's message now says whether its attestation is
    missing or invalid, gives the verifier's reason, says to run
    `brew update` first, as an outdated Homebrew cannot verify every new
    bottle, and where to report a bottle that is still rejected, and
    names the opt-out once (decision 11). A manifest that cannot be
    fetched is reported by the download queue with its URL and `curl`'s
    error, as any failed download is.

    `docs/Homebrew-Security-and-Supply-Chain.md` describes the check as
    it now is, including `HOMEBREW_NO_INSTALL_FROM_API` for environments
    that do not want to trust the API. `docs/Bottles.md` has the
    distribution contract for mirror operators.
17. **Catalogue sweep.** Done. `brew verify --tap=<tap>` verifies every
    bottle of every formula in a tap as `brew install` does, without
    downloading a bottle. Only Homebrew/core's bottles can be verified
    until PR 22, so every bottle of another tap is reported as a
    failure. It fetches the manifests through the download
    queue, indexes first and then the manifests they list, so a manifest
    that cannot be fetched fails its bottle and not the run. It reports
    how many bottles have a valid attestation, how many have none and
    are for systems that need none (decision 14), each failure and how
    many manifests it fetched in how long, as text or as JSON. `brew
    verify` applies the same rule to named formulae, so an unattested
    bottle for such a system is now a warning and not a failure. The
    rule follows the bottle's tag here and not the system that runs the
    sweep, so the bottles decision 14 notes that supported systems pour
    from an older macOS are counted with those that need none. The
    sweep would so pass if one of them lost its attestation, where an
    install on a supported macOS would fail. That is accepted for the
    gates: they are the bottles of five formulae, they verify and
    nothing builds them again, and no bottle joins them unattested, as
    one for a macOS that ages out was required while it was built for.

    The sweep reads formulae from the tap's files whatever
    `HOMEBREW_NO_INSTALL_FROM_API` says and refuses a tap that is not
    installed: the JSON API has only one system's bottle of each formula
    and none of the indices the tap pins, and an absent tap has no
    formulae, so either passed with little or nothing checked. A bottle
    whose index could not be fetched fails like one whose manifest could
    not be, where it was counted as having no attestation.

    For Homebrew/core it then reads the JSON API of each of the 16
    platforms and fails where the API names another bottle or manifest
    than the tap and its pinned index do, or has none for a bottle. It
    left out bottles that the API did not have yet, as the API lags the
    tap by up to 15 minutes, which review found on 15 December 2026 to
    pass bottles unreported. The decision that day: only disabled
    formulae are left out, which nothing installs or rebottles, they are
    counted and listed in the report and everything else fails. So the
    sweep first reads every platform's API and stops unless each was
    generated from the revision of the tap that is checked out
    (`formula_tap_git_head`), which the workflow checks out. A statement
    and a platform's API are dropped once used: keeping every statement
    cost 1.3 GB for 3,885 bottles.

    Homebrew/core's `attestation-sweep.yml` runs it daily on a macOS and
    a Linux runner from the checkout, with no token, writes the report
    to the job summary and comments on the reporting issue when a
    scheduled run fails. `docs/Common-Issues-for-Maintainers.md` says
    what to do then. It measures the rollout gates and stays as the
    monitor afterwards. `scheduled.yml` still verifies 250 formulae a
    day with `brew verify --os=all --arch=all`. That step is to be
    removed, as decided on 15 December 2026, once the sweep has passed
    on two consecutive days, which is also the rollout gate. The
    workflow sets `HOMEBREW_DOWNLOAD_CONCURRENCY` to 16, decided the
    same day, twice the eight downloads at a time of the run below, so
    its duration on a runner is still to be measured.

    Run on 14 December 2026 against all 8,784 formulae of Homebrew/core
    5cc3739, from an empty cache on macOS with eight downloads at a time
    as on a four-core runner: 52,493 of 52,630 bottles had a valid
    attestation, 134 had none and were for systems that need none, and
    the API agreed for all 16 platforms. Three failed, each an
    `x86_64_linux` bottle published with no attestation (`ekg2`, `tcc`
    and `yamcha`). All three formulae are disabled, so the sweep has
    left them out since and the developers gate waits only for two
    daily sweeps to pass. It fetched
    61,425 manifests in 3,773 seconds and took 64 minutes in all, on a
    machine that also ran specs for part of that. Fetching is nearly
    all of it, at about 16 manifests a second: verifying 18,024 bottles
    and comparing them with the API took 28 seconds in an earlier run.
    That run fetched with 36 downloads at a time and got 17,500
    manifests in its first 90 seconds, after which GitHub Packages made
    `curl` wait for minutes, so more downloads at a time are faster only
    up to a limit that is not measured.

    Run again on 15 December 2026 as the workflow does, with disabled
    formulae left out, the tap at the API's revision 064bac9 and 16
    downloads at a time, it passed: 51,349 of 51,459 bottles had a valid
    attestation, 110 had none and needed none, 167 disabled formulae
    were left out and the API of all 16 platforms named every bottle
    and manifest that the tap and the registry do. It fetched 60,093
    manifests in 3,389 seconds and took 58 minutes, so about 18
    manifests a second where eight downloads at a time got 16.

    The same run showed that a sweep cannot leave its manifests in the
    cache: every lookup of a download lists the cache's `downloads`
    directory, which took 46 ms with 23,700 manifests in it, and the
    sweep was down to six manifests a second and on course for hours.
    It now fetches and verifies 2,000 bottles at a time and removes the
    manifests it fetched for them, which kept the directory near 2,000
    files. Their symlinks stay until `brew cleanup`. The workflow has
    not run: that happens when it is merged.

### Rollout (weeks 10 to 13)

18. **Default for Homebrew developers.** Done: `HOMEBREW_DEVELOPER`
    implies verification, in `EnvConfig.verify_attestations?`, and
    `HOMEBREW_NO_VERIFY_ATTESTATIONS` still turns it off. Only the
    variable counts, not the developer mode that running a developer
    command switches on, so nobody is opted in by `brew verify` itself.
    `brew test-bot` sets the variable for most of what it runs, so the
    CI of every tap now verifies the Homebrew/core bottles those steps
    install. An install asks for verification of Homebrew/core bottles
    only (`FormulaInstaller#verify_bottle_attestation?`): a bottle of
    another tap went down the same path, which fetched its manifest
    only for `UnsupportedTapError` to be ignored and could fail the
    install on that fetch.
19. **Default for unstable users** and
20. **Default for stable users.** Done as one pull request, as decided
    on 14 December 2026: verification is on unless
    `HOMEBREW_NO_VERIFY_ATTESTATIONS` is set. Merging it to `main` is the
    unstable stage and the first stable tag cut afterwards is the stable
    stage, so the stable gate has to hold when that tag is cut or the
    pull request is reverted first. The gate keeps its seven days
    without a false rejection in CI, as decided on 15 December 2026, so
    no stable tag is cut in the seven days after the merge: one that
    cannot wait has the pull request reverted before it.
    `HOMEBREW_VERIFY_ATTESTATIONS` does nothing any more: its entry in
    `env_config.rb` says it is ignored and is hidden from the manpage,
    and the lines that set it in `brew test-bot` and Homebrew/brew's CI
    are removed. It and
    `HOMEBREW_NO_VERIFY_ATTESTATIONS` are to be deprecated at the next
    major release, as decided on 14 December 2026: each has a
    commented-out `odeprecated` in `env_config.rb` until then. The
    opt-out keeps working while it is deprecated, and the failure
    messages that name it (decision 11) have to stop doing so before it
    is disabled. The documentation and `.oss-scanner/threat_model.md` no
    longer describe verification as configuration-dependent. `brew
    tests` sets the opt-out for the specs' unattested fixture bottles.
    A bottle of a third-party tap is not verified until PR 22. On
    14 December 2026 a cold `brew reinstall hello` took
    1.125 ± 0.197 s unverified and
    1.111 ± 0.055 s verified by default in `brew benchmark`, which is
    within noise.

Each rollout PR quotes the gate results it relies on and is reverted, not
weakened, if a regression appears.

### Third-party taps (stretch)

21. **Third-party tap policy and publishing.** Done. A repository with no
    policy of its own in the verifier is held to a tap's: the bundle has
    to be signed by a GitHub Actions workflow of that repository, named
    in any case as Homebrew names taps in lower case. Workflow, ref,
    runner and numeric IDs are not checked, as nothing knows them for an
    arbitrary tap. A repository that has a policy is held to it however
    its name is cased. `brew pr-upload --attestation-bundle` verifies a
    third-party tap's bundles under the repository that the bottle JSON's
    `tap_git_remote` names, or failing that the one its root URL does,
    so nothing is published that PR 22 would reject. The `brew tap-new`
    publish workflow now runs `brew pr-pull --no-upload`, then
    `actions/attest`, then `brew pr-upload`, so no bottle is uploaded
    before it is attested, and a GitHub Packages tap passes the bundles.
    `brew tap-new` now creates such a tap by default, as decided on
    14 December 2026, so that a new tap attests with nothing asked of
    its author: a package that a workflow creates with the job's token
    takes the visibility of its repository. `--github-releases` creates
    the former default, whose workflows hold no `--attestation-bundle`.
    Bottles on GitHub Releases have no manifest and get no verifiable
    bundle, as decided the same day. `brew tap-new` also writes
    `attestations.json` for a GitHub Packages tap, which says that the
    tap attests every bottle (decision 12), and `docs/Bottles.md` tells
    the authors of existing taps what to add. Bottles of such a tap have
    to be published by its workflow: `brew pr-pull` run locally uploads
    them with no bundle, so the tap guide says not to. Nothing refuses
    them until PR 22. Not done:
    `brew pr-upload` attesting by itself, which would have spared
    existing taps a workflow change but needs a Sigstore signer in Ruby
    where the workflows have `actions/attest`. The workflow has not run
    in a real tap.
22. **Verify third-party tap bottles.** Read a tap bottle's bundle from
    its manifest and verify it under PR 21's policy. A bundle that does
    not verify is fatal, as is a manifest that does not match the block's
    `manifest_sha256`. A bottle with no bundle, or whose own manifest
    cannot be fetched, fails if its tap says that it attests (decision
    12). Otherwise it is not verified and does not fail. Specs cover
    both, a bundle from another repository and a tap with a custom
    remote.

### Bottle manifest digest

Mandatory for Homebrew/core and part of the distribution design: PR 2 adds
the DSL and the check of the index, PR 3 the per-platform digest in the
API and the direct fetch, PR 9 writes digests at upload and PR 11 pins
existing bottles in bulk and then requires a digest in every Homebrew/core
bottle block. Third-party taps get digests from `brew pr-upload` too,
whether or not they attest, but are not required to have them.

The bottle index is fetched through a mutable tag with no expected digest,
so whoever controls the registry, a mirror or the tag can alter it. They
cannot make a different bottle verify, but the index's copy of the tab
steers decisions made before the bottle is downloaded: runtime dependency
resolution (`FormulaInstaller#determine_bottle_tab_attributes`), whether
the bottle may pour at this prefix (`Bottle#compatible_locations_from_tab?`)
and whether it is relocated (`Bottle#skip_relocation?`). The build revision
and SBOM annotations are equally unsigned.

The fix is one digest per bottle block, as one index lists every
platform's bottle, from which every manifest a client reads is checked.
The attribute is `manifest_sha256`:

```ruby
bottle do
  rebuild 1
  manifest_sha256 "c847599789efade500c448e8b302fc9a3f985e1e4370e91b339b839b2205d984"
  sha256 cellar: :any_skip_relocation, arm64_golden_gate: "4dd2596c2e89..."
  sha256 cellar: :any_skip_relocation, arm64_tahoe:       "ae6237e3001b..."
  sha256                               x86_64_linux:      "ab40f4006173..."
end
```

One digest covers several files because each file names the next by
SHA-256: the index lists the digest of every per-platform manifest, and
each per-platform manifest holds its tab, sizes and SBOM inline and lists
its bottle's digest. Checked on 420 sampled packages: all 2,762
per-platform manifests hash to the digest their index lists, repeat every
annotation `Resource::BottleManifest` reads with the same value and list
the bottle named by `sh.brew.bottle.digest`. The tap commit a manifest
records (`org.opencontainers.image.revision`) is the one the bottle was
built from, not the one that adds the bottle block, so a digest in the
block is not circular.

- It covers the whole index and, through the per-platform digests the
  index lists, every platform's tab, SBOM, sizes, build revision and
  bundle, with the trust that already covers bottle checksums: a reviewed
  commit and the signed JSON API.
- It needs no extra request and no Sigstore, so it holds even where
  attestation verification is disabled.
- Fetched by digest, a manifest is immutable. It can be cached for ever
  and cannot go stale, and a later rewrite by `--keep-old` or the mirror
  never breaks a client with older metadata, as GitHub Packages keeps
  superseded indexes as untagged versions.
- A registry cannot strip the bundle of a tap bottle whose block has the
  digest.

Its costs:

- It changes the formula DSL and everything that reads or writes bottle
  blocks: `BottleSpecification`, `brew bottle --merge --write`,
  `Formula#bottle_hash`, the JSON API and its internal structs, the bottle
  RuboCops and the documentation.
- The DSL must be in a stable brew release before homebrew/core uses it:
  an older client reading formula files, rather than the API, fails on
  an unknown `bottle do` method. Hence PR 2 comes first.
- `brew pr-upload` must build the index before it writes and commits the
  bottle block. Today it commits first and builds the index while
  uploading.
- Every index rewrite needs a formula commit with the new digest. In
  normal operation indexes only change when `brew pr-upload` adds
  bottles, which already commits. The exception is the one-off mirror in
  PR 11.
- A pinned index missing from the registry, e.g. after a clean-up of
  untagged package versions, fails that formula for everyone.
- Digests do not compress. The per-platform internal API grows from
  16.0 to 16.9 MB, 3.8 to 4.2 MB as served with gzip, and
  `api/formula.jws.json` from 34.8 to 35.5 MB, 5.2 to 5.6 MB gzipped.

What a tampered manifest can do, from the code that reads it: change the
minimum dependency versions a bottle demands, so an outdated dependency
is left in place or a dependent is not upgraded
(`FormulaInstaller#expand_dependencies_for_formula_once`, `upgrade.rb`);
claim a different build prefix, so a bottle is refused and built from
source or poured with the wrong relocation; put false data in the
installed SBOM; and remove the bundle of a tap bottle fetched by tag so
it installs unverified. No path from it to running attacker code was
found: the bottle itself stays covered by its checksum and attestation.

Who can tamper, and what a checked digest stops. The registry side is
GitHub Packages and its CDN, a mirror or pull-through proxy, a network
attacker and any holder of a token with package write access, which
every publishing workflow has. Today it can alter any manifest.

| Attacker | Chosen: per-platform digest from the API | Index digest from the API (A or E) | Digests from a tap checkout |
|---|---|---|---|
| Registry side | stopped | stopped | stopped |
| API signing key or API generator | substitutes a manifest | substitutes a manifest | not in the path |
| Commit access to the tap | substitutes a manifest | substitutes a manifest | substitutes a manifest |
| Fault in the generator's derivation | install fails | cannot happen | cannot happen |

A client that reads its digests from the API gains nothing by also
fetching and checking the index: both digests come from the same signed
file, which already supplies the bottle checksum and the checksum of
formula source the client runs. So the chosen design is as strong as
checking the index for those clients. Checking the index helps only when
its digest comes from somewhere else, the tap checkout, and that takes
the API out of the path for every checksum, not just this one.
`HOMEBREW_NO_INSTALL_FROM_API` is therefore the setting for sensitive
environments, and no new one is needed. It trades trust in the API
signature for trust in the tap's Git hosting, as brew does not verify
commit signatures.

How the chosen design uses the digest:

- The API generator fetches each index by its pinned digest, checks it
  and writes each platform's manifest digest into that platform's signed
  API file. It fails on a mismatch, and the catalogue sweep derives the
  digests again independently.
- A client installing from the API checks its per-platform manifest
  against the API digest and that it names the bottle checksum it
  expects.
- A client with no API digest fetches the index by the block's digest,
  then the per-platform manifest it lists, checking both.
- Existing bottles are pinned in the same pass that adds their bundles,
  because a bundle changes the per-platform digests the index lists.
- GitHub Packages counts downloads per manifest. PR 7 confirmed that
  fetching the index by digest counts against the same version as
  fetching it by tag, and that fetching only per-platform manifests moves
  the counts to those untagged manifests and gives per-platform counts
  for the first time. The package overview sums them all, so
  `brew info --github-packages-downloads` reads the same totals for API
  installs; a client that starts from a bottle block is counted for the
  index and for the manifest, which the distribution contract accepts.

Considered instead of the DSL change:

- one manifest digest per platform in the block, which lets every client
  check the block's own value in one request with no derivation,
  but puts 53,752 digests in homebrew/core where one per formula is 8,724
  and adds about 2.5 MB to gzipped `api/formula.jws.json`, scaled from
  the one-digest measurement above;
- sign the tab: add each bottle's tab digest as a further subject of the
  attestation Homebrew already creates, and have the client require a
  signed subject matching the `sh.brew.tab` it was served. No extra
  request and no formula or API change, but it covers the tab only, and
  only bottles attested after the change;
- attest the index digest, which needs no API or formula change but one
  more request, since an index cannot contain its own attestation.

## Risks

| Risk | Mitigation |
|---|---|
| GitHub Packages limits manifest annotations or removes manifests that no tag reaches | PR 7 found a 646 KB annotation served today, three times the largest possible bundle, and every superseded index it sampled kept since 2021; a current bottle's per-platform manifest is always listed by a tagged index. Not yet observed: a per-platform manifest that only a superseded index lists, which PR 7's push checks and PR 11's first formulae cover |
| Rewriting the manifests of every current bottle breaks installs | PR 11 adds only the bundle, compares everything else before and after, starts with a handful of formulae and is resumable |
| Some current bottles have no valid attestation | PR 11 census and coverage report; rebottle until none remain for systems still built for; the developers gate also needs the bottles for an older macOS that six formulae give such systems, none of which needs a rebottle; of the rest, a bottle with no attestation installs unverified where none is required and one with an invalid attestation fails everywhere (decision 14) |
| A Sigstore key rotation or GitHub's move to Rekor v2 outpaces stable tags | PR 15 refresh, canary on the latest stable tag and rotation policy; `verify_bundle` rejects Rekor v2 until a real DSSE fixture and reviewed timestamp-authority support are available (design decision 1) |
| A stale trusted root or a new bundle form stops every publish once PR 10 lands | Intended, as installs are unaffected (design decision 6); PR 15's refresh from week 7; the `actions/attest` pin changes in one workflow first (item 10); reverting PR 10 resumes publishing |
| Homebrew's verifier lacks the former gem's outside review and use by other consumers | OpenSSL cryptography, exact input form, real and tampered fixtures, differential and mutation checks; independent security review, fuzzing and macOS/Linux catalogue coverage before rollout |
| API generation fails when GitHub Packages is unreachable or a pinned index is missing | Indexes are cached by digest, so a run fetches only new ones; a failed run leaves the previous API published; generation already depends on GitHub Packages for the executables database |
| The API carries a wrong per-platform digest | Installs fail closed, as the client checks the manifest names its bottle; the generator fails on any mismatch and the sweep derives the digests again daily |
| Download counts move from the index to per-platform manifests | They do, and PR 7 found the package overview that `brew info --github-packages-downloads` reads sums every version, so its totals do not change for API installs. From PR 12 a client that starts from a bottle block is counted for the index and for the manifest: accepted in the distribution contract, as the total counts requests, not installs; in one sample 15% of a week of `ca-certificates` requests still went to its index |
| Mirrors and proxies do not serve bundles | They travel in a manifest, which a mirror already has to serve; PR 7 found three public pull-through proxies serve manifests by digest byte for byte, with an Artifactory-style proxy still to try; contract documented before the stable gate |
| Slow links or `HOMEBREW_DOWNLOAD_CONCURRENCY=1` regress | Benchmarked in PR 12; API installs download fewer manifest bytes than today and nothing on a cache hit |
| GitHub Packages throttles anonymous requests | No extra request for API installs; the sweep measures retrieval reliability against bottle retrieval |
| A bug or stale trusted root on Homebrew's side makes valid bottles fail for everyone once this is the default | Publish-time verification, canary and sweep catch it first; messages name `HOMEBREW_NO_VERIFY_ATTESTATIONS`; each stage reverts with one PR |

## Open questions

- Are Homebrew's CI and the catalogue sweep enough to judge the gates, or is
  an anonymous analytics event for verification failures wanted?
- For a bottle with no valid attestation that can be rebottled, is that always acceptable or
  is a one-off, separately allow-listed re-attestation workflow needed? It
  could also retire the backfill special cases from the client, at the
  price of Homebrew re-signing bottles it did not publish under that
  identity.
- Is delivering the trusted root with `brew update` enough for stable users
  who update rarely, or should it also travel in the signed JSON API?

## Success criteria

- `brew install` verifies every Homebrew/core bottle by default with no
  `gh`, no token and no request to `api.github.com`.
- Every current Homebrew/core bottle has a valid bundle retrievable
  anonymously from GitHub Packages, proven daily by the sweep.
- An API install fetches one manifest per bottle, smaller than today's
  index and checked against a digest.
- Every current Homebrew/core bottle has a manifest digest in its formula
  and the API, enforced by `brew audit` and the API generator.
- A reinstall from cache verifies with the network disabled.
- The performance targets above hold in `brew benchmark`.
- Every tampering, replay, outage and identity test fails closed.
- `attestation.rb` no longer references `gh`, tokens or the attestation API
  on any install path.
