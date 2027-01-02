---
last_review_date: "2026-10-25"
---

# Bottles (Binary Packages)

Bottles are produced by installing a formula with `brew install --build-bottle <formula>` and then bottling it with `brew bottle <formula>`. This generates a bottle file in the current directory and outputs the bottle DSL for insertion into the formula file.

For private bottle distribution across a team, see [internal software delivery](Homebrew-Fleet-Management.md#publish-internal-tools-through-private-taps) and [download mirror policy](Homebrew-Package-Policies.md#use-mirrors-without-weakening-verification).
For installed build evidence, see [SBOM discovery and collection](Homebrew-Inventory-and-SBOM.md#collect-formula-software-bills-of-materials).

## Usage

When the formula being installed defines a bottle matching your system, it will be downloaded and installed automatically when you run `brew install <formula>`.

Bottles are not used when:

- the user requests it (by specifying `--build-from-source`),
- the formula requests it (with `pour_bottle?`),
- any options are specified during installation (bottles are all compiled with default options),
- the bottle is not up to date (e.g. missing or mismatched checksum),
- the bottle's `cellar` is neither relocatable nor compatible with the current `HOMEBREW_PREFIX` and `HOMEBREW_CELLAR`.

## Creation

Bottles for `homebrew/core` formulae are created by [BrewTestBot](BrewTestBot.md) when a pull request is submitted. If the formula builds successfully on each supported platform and a maintainer approves the change, BrewTestBot updates its `bottle do` block and uploads each bottle to [GitHub Packages](https://github.com/orgs/Homebrew/packages).

By default, Homebrew targets the oldest CPU generation supported for the operating system and architecture being bottled.
For 64-bit x86 builds, the baseline is Core 2 unless the platform definition specifies a newer minimum.
This makes the bottle usable across the supported hardware range.

Use `--bottle-arch=` only when the formula intentionally requires another architecture and its compatibility has been reviewed.
A bottle built for a newer CPU can fail with an illegal-instruction error on older supported hardware.

## Format

Bottles are simple gzipped tarballs of compiled binaries.
The formula name, version, target operating system and rebuild version are stored in the filename.
Other metadata is in the formula's bottle DSL.
Eligible stable `homebrew/core` bottles store installed formula metadata in `<formula>/<version>/.brew/<formula>.json`.
The snapshot includes services, caveats and declarative post-install steps.
Build and test code stays in the tap.
Formulae with an `:all` bottle keep the original recipe so the bottle contents stay identical across platforms.
Older bottles, third-party taps and formulae with a Ruby `post_install` hook can still contain the original recipe.

`brew update` converts existing stable core kegs when it can read the installed Ruby recipe without executing it and verify that the JSON preserves its metadata.
It leaves unsupported recipes in place.

## Bottle DSL (domain specific language)

Bottles are specified in formula definitions by a DSL contained within a `bottle do ... end` block.

A simple (and typical) example:

```ruby
bottle do
  sha256 arm64_tahoe: "a9ae578b05c3da46cedc07dd428d94a856aeae7f3ef80a0f405bf89b8cde893a"
  sha256 tahoe:       "5dc376aa20241233b76e2ec2c1d4e862443a0250916b2838a1ff871e8a6dc2c5"
  sha256 sequoia:     "924afbbc16549d8c2b80544fd03104ff8c17a4b1460238e3ed17a1313391a2af"
end
```

A full example:

```ruby
bottle do
  root_url "https://example.com"
  rebuild 4
  manifest_sha256 "c847599789efade500c448e8b302fc9a3f985e1e4370e91b339b839b2205d984"
  sha256 cellar: "/opt/homebrew/Cellar", arm64_tahoe: "a9ae578b05c3da46cedc07dd428d94a856aeae7f3ef80a0f405bf89b8cde893a"
  sha256 cellar: :any,                   tahoe:       "5dc376aa20241233b76e2ec2c1d4e862443a0250916b2838a1ff871e8a6dc2c5"
  sha256                                 sequoia:     "924afbbc16549d8c2b80544fd03104ff8c17a4b1460238e3ed17a1313391a2af"
end
```

Use the `all:` tag for a platform-independent bottle whose contents are identical and usable on every supported operating system and architecture.

### Root URL (`root_url`)

Optionally contains the URL root used to determine bottle URLs.

By default this is omitted and Homebrew's default bottle URL root is used. This may be useful for taps that wish to provide bottles for their formulae or cater to a non-default `HOMEBREW_CELLAR`.

### Cellar (`cellar`)

The `cellar` parameter describes how Homebrew can relocate each bottle.

- `:any_skip_relocation` and `:any` allow any Cellar. Both can require text substitutions. `:any` also allows Homebrew to rewrite binary linkage.
- `:any_shorter` records a successful installation and test of this bottle at a shorter prefix on the specified platform. Embedded paths still need to fit in the space reserved at build time.
- A path specifies the build Cellar. Omitting `cellar` defaults to the platform's standard Cellar. Neither records a successful shorter-prefix test.

When a new homebrew/core bottle is eligible for publication and pinned to the default Cellar, `brew test-bot` tries a pour at a prefix one byte shorter than the platform default.
It verifies the bottle and dependency receipts, checks linkage and runs the formula's test with the build installation hidden.
For compatibility with older clients, homebrew/core logs the result and keeps the original Cellar.
Homebrew/brew CI uses `--test-default-formula` to exercise writing `any_shorter` to the bottle JSON after a successful trial.

Each trial uses a fresh directory under `/opt/hb` on Linux and macOS. Homebrew's Docker images provide `/opt/hb` for `linuxbrew`.
During setup for eligible builds, `brew test-bot` tries to create `/opt/hb` if missing. Only GitHub-hosted runners retry with non-interactive `sudo` after a permission error.
If setup cannot provide a writable directory, test-bot warns once and skips the shorter-prefix trials. Normal bottle tests continue.
On self-hosted runners without permission to create it, provision `/opt/hb` as a physical directory owned by the runner user with mode `0700`.

For `:any_shorter` and bottles with an explicit or implicit build Cellar, Homebrew attempts in-place patching by default when both `HOMEBREW_PREFIX` and `HOMEBREW_CELLAR` fit within their respective build-time byte lengths. A padded bottle records its longer build prefix in the manifest. Set `HOMEBREW_NO_RELOCATE_BUILD_PREFIX=1` to require matching paths for these bottles.

### Rebuild version (`rebuild`)

Optionally contains the rebuild version of the bottle.

Sometimes a bottle must be updated without changing the formula version or revision, such as after a bottle-only packaging correction.
In that case `rebuild` has a value of `1` or greater.

### Manifest checksum (`manifest_sha256`)

Optionally contains the SHA-256 hash of the GitHub Packages manifest that lists every bottle in the block.

When it is present, Homebrew fetches the manifest by this hash and refuses it if its contents do not match.
It must be removed or updated whenever a bottle is added to or changed in the block.
`brew pr-upload` writes it for bottles it uploads to GitHub Packages.

### Checksum (`sha256`)

Contains the SHA-256 hash of the bottle for the given OS/architecture.

## Formula DSL

An additional bottle-related method is available in the formula DSL.

### Pour bottle (`pour_bottle?`)

Optionally returns a boolean to indicate whether a bottle should be used when installing this formula.

For example a bottle may break if a related formula has been compiled with non-default options, so this method could check for that case and return `false`.

A full example:

```ruby
pour_bottle? do
  reason "The bottle needs to be installed into #{Homebrew::DEFAULT_PREFIX}."
  satisfy { HOMEBREW_PREFIX.to_s == Homebrew::DEFAULT_PREFIX }
end
```

Commonly used `pour_bottle?` conditions can be added as preset symbols to the `pour_bottle?` method, allowing them to be specified like this:

```ruby
pour_bottle? only_if: :default_prefix
pour_bottle? only_if: :clt_installed
```

## Attestations and mirrors

A `homebrew/core` bottle is published with a [build provenance attestation](Homebrew-Security-and-Supply-Chain.md#bottle-provenance-attestations), which `brew` verifies before it pours the bottle.
The attestation is not a separate download.
It is a Sigstore bundle, as JSON text, in the `sh.brew.attestation` annotation of the bottle's own OCI image manifest, beside the `sh.brew.tab` annotation that `brew` reads for every bottle.
The image index that lists the bottles of a formula version does not hold it.

`brew` reaches that manifest in one of three ways:

- With the JSON API, which has the digest of each bottle's own manifest, it requests `<root_url>/<formula>/manifests/sha256:<digest>`.
- With a bottle block that has a [`manifest_sha256`](#manifest-checksum-manifest_sha256), it requests the index by that digest and then the manifest by the digest the index lists for the bottle.
- With a bottle block that has none, it requests the index by its `<version>[-<rebuild>]` tag and carries on from there.

Whatever it requested by digest it refuses unless the SHA-256 of the body is that digest, and it verifies the attestation offline with what is in the Homebrew/brew checkout.
A mirror or proxy is therefore not trusted, needs no GitHub token and has no attestation service to run, but it does have to pass manifests on unchanged:

- A registry proxy used through `HOMEBREW_ARTIFACT_DOMAIN` must serve indexes and manifests by digest, byte for byte.
  One that parses and writes them out again changes their digest.
- Requests name exactly the media type they expect in their `Accept` header: `application/vnd.oci.image.index.v1+json` for an index and `application/vnd.oci.image.manifest.v1+json` for a manifest.
- A manifest can be up to 4 MB.
  An attestation adds from 11 KB to about 210 KB to a manifest.
- A `HOMEBREW_BOTTLE_DOMAIN` mirror that only has bottle archives needs no change: `brew` asks it for each manifest first and then GitHub Packages.
  Machines that cannot reach GitHub Packages need the mirror to have every manifest by digest.

`brew verify <formula>` checks that a bottle's attestation is reachable and valid through whichever of these is configured, without downloading the bottle.

### Attestations for third-party taps

A tap whose bottles are on GitHub Packages can publish an attestation with each of them in the same way.
The `publish.yml` workflow that `brew tap-new` generates does so by default: it runs `brew pr-pull --no-upload`, attests the bottles with [`actions/attest`](https://github.com/actions/attest) and passes that action's `bundle-path` output to `brew pr-upload --attestation-bundle`.
`brew pr-upload` then refuses to upload a bottle unless one of the bundles attests it and was signed by a GitHub Actions workflow of the repository that the tap's remote names.
If that remote is not a GitHub repository, the bundle has to be from the repository that the bottles are uploaded to.
`brew` cannot verify these bottles when installing them: it refuses them if the tap's `attestations.json` requires attestations (see below) and otherwise installs them unverified.
An existing tap gains attestations by taking those steps from the [workflow template](https://github.com/Homebrew/brew/blob/HEAD/.github/workflows/tap-new-publish.yml).

A tap says that every one of its bottles has an attestation with an `attestations.json` file in its root that holds `{ "required": true }`.
`brew tap-new` writes it for a tap on GitHub Packages.
Add it to an existing tap only once every bottle has been published again with an attestation.

`brew` verifies the attestation that a tap's bottle was published with before it pours the bottle, against the GitHub repository that the tap's remote names.
A `homebrew/core` bottle that a tap's formula uses, by setting no `root_url` or `homebrew/core`'s, is verified against `homebrew/core` instead.
An attestation that does not verify is fatal.
Renaming or transferring a tap's repository changes the name that `brew update` sets as its remote, so bottles attested before then are refused until they are published again.
A bottle that has none, or whose manifest cannot be fetched, is refused if its tap has that `attestations.json` and installs unverified as before if it has not.

Bottles on GitHub Releases have no manifest to hold a bundle, so their attestations are only in GitHub's attestation store, which `brew` does not read.
A private repository cannot publish this way: GitHub signs its attestations with its own Sigstore instance, which has no transparency log, and `brew pr-upload` accepts only bundles of the public one.
Create a private tap with `brew tap-new --private`, whose workflows attest nothing and which has no `attestations.json`.
