---
last_review_date: "2026-10-25"
---

# How to Create and Maintain a Tap

[Taps](Taps.md) are external sources of Homebrew formulae, casks and/or external commands. They can be created by anyone to provide their own formulae, casks and/or external commands to any Homebrew user.

For private repositories used by teams, see [internal software delivery and unattended credentials](Homebrew-Fleet-Management.md#publish-internal-tools-through-private-taps).
Apply [tap trust and package policies](Homebrew-Package-Policies.md) when deploying the tap across devices.

## Creating a tap

A tap is usually a Git repository available online, but you can use anything as long as it’s a protocol that Git understands, or even just a directory with files in it. If hosted on GitHub, we recommend that the repository’s name start with `homebrew-` so the short `brew tap` command can be used. See the [`brew` manual page](Manpage.md) for more information on repository naming.

The `brew tap-new` command can be used to create a new tap along with some template files:

```console
$ brew tap-new $YOUR_GITHUB_USERNAME/homebrew-tap
Initialized empty Git repository in /opt/homebrew/Library/Taps/$YOUR_GITHUB_USERNAME/homebrew-tap/.git/
...
==> Created $YOUR_GITHUB_USERNAME/tap
/opt/homebrew/Library/Taps/$YOUR_GITHUB_USERNAME/homebrew-tap
```

This creates a local tap with the proper directory structure.
Next, you can push it to a new GitHub repository by running (from any directory):

```console
$ brew install gh
...
$ gh repo create $YOUR_GITHUB_USERNAME/homebrew-tap --push --public --source "$(brew --repository $YOUR_GITHUB_USERNAME/homebrew-tap)"
✓ Created repository $YOUR_GITHUB_USERNAME/homebrew-tap on github.com
  https://github.com/$YOUR_GITHUB_USERNAME/homebrew-tap
✓ Added remote https://github.com/$YOUR_GITHUB_USERNAME/homebrew-tap.git
...
✓ Pushed commits to https://github.com/$YOUR_GITHUB_USERNAME/homebrew-tap.git
```

Assuming you leave the default `.github/workflows` files in place, "bottles" (binary packages) will be built by GitHub Actions and uploaded to GitHub Packages.
After reviewing a pull request and checking that the pull request checks passed, publish its bottles by running the generated `brew pr-pull` workflow with the pull request number and the reviewed commit SHA.
In the tap's GitHub repository, open the **Actions** tab, choose the **brew pr-pull** workflow, select **Run workflow**, enter the pull request number and the expected head SHA, then select **Run workflow**.
The head SHA is optional but we recommend it for improved security: without it the workflow publishes whatever the pull request's head is when it runs, which may be newer than the commit you reviewed, and with it the workflow fails rather than publishing bottles for a different commit.

The workflow publishes a [build provenance attestation](Bottles.md#attestations-for-third-party-taps) with each bottle.
`brew` verifies it before installing the bottle and, as the tap's `attestations.json` says that every bottle has one, refuses a bottle that has none.
Only the workflow can attest, so do not publish such a tap's bottles by running `brew pr-pull` yourself.
For a private repository, run `brew tap-new --private`: its workflows attest nothing, as `brew` cannot verify the [attestations of a private repository](Bottles.md#attestations-for-third-party-taps).

If you run `brew tap-new --github-releases`, bottles are [uploaded to GitHub Releases](https://brew.sh/2020/11/18/homebrew-tap-with-bottles-uploaded-to-github-releases) instead, without an attestation that `brew` can verify.
You can then also publish with `brew pr-pull` locally, where we again recommend passing `--head-sha`:

```console
brew pr-pull --tap=$YOUR_GITHUB_USERNAME/tap --head-sha=0123456789abcdef0123456789abcdef01234567 123
```

Tap formulae follow the same format as the core’s ones, and can be added under either the `Formula` subdirectory, the `HomebrewFormula` subdirectory or the repository’s root. The first available directory is used, other locations will be ignored. We recommend the use of subdirectories because it makes the repository organisation easier to grasp, and top-level files are not mixed with formulae.

See [homebrew/core](https://github.com/Homebrew/homebrew-core) for an example of a tap with a `Formula` subdirectory.

### Creating your formula or cask

Run `brew create` to create a formula or cask file in your tap and open it in your text editor:

```console
$ brew create https://mirror.ibcp.fr/pub/gnu/wget/wget-1.25.0.tar.gz --tap $YOUR_GITHUB_USERNAME/homebrew-tap --set-name $YOUR_GITHUB_USERNAME-wget
==> Downloading from https://mirror.ibcp.fr/pub/gnu/wget/wget-1.25.0.tar.gz
...
Editing /opt/homebrew/Library/Taps/$YOUR_GITHUB_USERNAME/homebrew-tap/Formula/$YOUR_GITHUB_USERNAME-wget.rb
```

After that, follow the [Adding Software to Homebrew](Adding-Software-to-Homebrew.md) guide to create your formula or cask file.

Finally, `git add`, `git commit` and `git push` your formula or cask to your tap and others can use it too.

### Reading Ruby package metadata

Homebrew uses Prism to inspect local Ruby definitions without evaluating the source for package queries such as `brew info`, `outdated`, `deps`, `uses`, `options` and `list`.
This also applies to `brew desc`, `search`, `home`, `leaves`, `missing`, `install --dry-run` and the `--prefix`, `--cellar`, `--caskroom` and `--cache` path queries.
Declare options with literal names and descriptions so Homebrew can find them even when another field is dynamic.
Keep metadata in a single formula class or cask block and use literal arguments.
The reader understands common platform and bottle blocks and selected cask substitutions such as `#{version}` and `#{arch}`.
It rejects unsupported metadata expressions without falling back to Ruby.
If a catalogue scan such as `brew uses` cannot read a definition, it reports the error and exits unsuccessfully even if it found some matches.
When scanning installed formulae, Homebrew warns about unreadable recipes and continues with the others.
`brew info --json` lists fields it cannot determine in `unavailable_fields` and sets their values to `null`.
This includes computed caveats, service definitions and metadata that depends on a skipped livecheck block.
`brew test` reads metadata in the parent process and loads the recipe in a child process to run the test.
Commands that run actions, including a real `brew install`, can still evaluate the entire Ruby file, so only use taps you trust.

### JSONC package definitions

During the pilot, only homebrew/core supports JSONC formulae and only homebrew/cask supports JSONC casks.
JSONC allows JavaScript-style line or block comments and trailing commas.
Homebrew ignores `.json` files when looking for packages in taps.
Use Ruby for dynamic metadata, caveats or custom build logic.
Use `Formula/<name>.jsonc` or `Casks/<token>.jsonc`, keeping any existing sharding.
Replace the Ruby file and update any alias symlinks in the same commit so each package has one definition.
Homebrew infers the package identity from its path, so any explicit formula `name` or cask `token` must match the filename.

Run `brew style --changed` to validate definitions against the [formula schema](https://github.com/Homebrew/brew/blob/main/Library/Homebrew/data/schemas/formula.json) or [cask schema](https://github.com/Homebrew/brew/blob/main/Library/Homebrew/data/schemas/cask.json).
The schemas describe the parsed data and can also be associated with the relevant directories in your editor.
The loaders also check package-specific constraints such as valid bottle tags.
Use the experimental `brew create --jsonc` or `brew create --jsonc --cask` to generate a template.

Formulae and casks require a literal `url`, a string `version` and the download's lowercase `sha256`.
Use an HTTP, HTTPS or local file URL for a stable archive and update all three fields together.
Omit optional fields such as `desc` and `homepage` when they have no value.
Homebrew rejects duplicate and unknown keys.
An API response or an installation receipt has a different schema.

#### Formula example

A simple `Formula/z80dasm.jsonc` can build with the standard configure arguments and check the output of an installed executable.

```jsonc
{
  "desc": "Disassembler for the Zilog Z80 microprocessor and compatibles",
  "homepage": "https://www.tablix.org/~avian/blog/articles/z80dasm/",
  "url": "https://www.tablix.org/~avian/z80dasm/z80dasm-1.2.0.tar.gz",
  "version": "1.2.0",
  "sha256": "8da2c4a58a3917a8229dec0da97e718f90ede84985424d74456575bf5acfeec8",
  "license": "GPL-2.0-or-later",
  "install": ["configure", "make install"],
  "test": [{"run": "bin/z80dasm", "args": ["--help"], "output": "Z80"}]
}
```

Choose one complete `install` sequence.
Homebrew supplies the commands, build directories and standard arguments.

| Build system | `install` | Build dependencies |
| --- | --- | --- |
| Autotools | `["configure", "make install"]` or `["configure", "make", "make install"]` | |
| CMake | `["cmake", "cmake --build", "cmake --install"]` | `cmake` |
| Meson | `["meson setup", "meson compile", "meson install"]` | `meson`, `ninja` |
| Go | `["go build"]` | `go` |
| Rust | `["cargo install"]` | `rust` |
| Zig | `["zig build"]` | `zig` |

Declare `build`, `runtime` and `test` dependencies with `depends_on`, for example `"depends_on": {"cmake": "build", "zlib": "runtime"}`.
Formulae can also specify `mirrors` as an array of URLs, `revision` and `compatibility_version` as non-negative integers and `license` as a string.

Each `test` or `post_install` step runs a program under `bin/`, `sbin/` or `libexec/` in the installed prefix.
Pass literal arguments in `args`, for example `"post_install": [{"run": "bin/example", "args": ["--init"]}]`.
Each command must succeed.
A test can supply a string as `stdin` and require standard output to contain the string in `output`.
Keep Ruby if you cannot preserve the functional tests.

Reading a JSONC file does not execute recipe code.
Fetching dependencies, building and running installed programs can still execute upstream code.
Homebrew requests network isolation for builds, post-install commands and tests by default.
Enforcement depends on the sandbox and local network policy.
Go, Rust and Zig fetch dependencies in a separate phase.

Use the usual `brew install --build-bottle`, `brew bottle --json` and `brew bottle --merge --write` workflow.
Homebrew manages the `bottle` object.
Rebuild bottles on migration so newly installed kegs no longer carry the old Ruby recipe.
Eligible stable `homebrew/core` bottles use an [installed metadata snapshot](Bottles.md#format).

#### Cask example

A cask such as `Casks/anybar.jsonc` lists its artifacts in installation order.

```jsonc
{
  "token": "anybar",
  "version": "0.2.3",
  "sha256": "c87dbc6aff5411676a471e84905d69c671b62b93b1210bd95c9d776d087de95c",
  "url": "https://github.com/tonsky/AnyBar/releases/download/0.2.3/AnyBar-0.2.3.zip",
  "name": ["AnyBar"],
  "desc": "Menu bar status indicator",
  "homepage": "https://github.com/tonsky/AnyBar",
  "depends_on": {"macos": {}},
  "artifacts": [{"app": ["AnyBar.app"]}, {"zap": []}],
}
```

Use one relative source path per `app`, `binary`, `font` or `manpage` artifact.
A binary inside an installed app may use the `$APPDIR/` prefix.
An empty `zap` records that there are no extra files to remove.
Casks can specify a boolean `auto_updates` and list dependencies under `formula` or `cask` in `depends_on`.
Use `"linux": {}` for Linux-only casks.
Keep casks that require installer scripts, flight blocks or custom removal steps in Ruby.

### Extracting a historical formula into your tap

If you want to keep an older formula version in your tap, `brew extract` can copy a historical version from `homebrew/core` into it:

```console
brew extract --version=1.2.3 foo $YOUR_GITHUB_USERNAME/homebrew-tap
```

This only creates the formula file in your tap. You are then responsible for committing it, pushing it, and maintaining it, including fixing deprecations and applying security updates. If you want the simpler workflow that both extracts and installs, use `brew version-install` instead. See [Locking installed formulae at specific versions](Versions.md#locking-installed-formulae-at-specific-versions) for the tradeoffs and support boundaries of these approaches.

### Naming your formulae to avoid clashes

If a formula in your tap has the same name as a Homebrew/homebrew-core formula they cannot be installed side-by-side. If you wish to create a different version of a formula that's in Homebrew/homebrew-core (e.g. with `option`s) consider giving it a different name; e.g. `nginx-full` for a more full-featured `nginx` formula. This will allow both `nginx` and `nginx-full` to be installed at the same time (assuming one is [keg-only](FAQ.md#what-does-keg-only-mean) or the linked files do not clash).

## Installing

There are two ways users can install formulae from your tap:

### Direct installation (recommended)

Users can install any of your formulae directly with `brew install user/repository/formula`. Homebrew will automatically add your tap before installing the formula:

```console
$ brew install alice/homebrew-tap/my-script
==> Tapping alice/homebrew-tap
Cloning into '/opt/homebrew/Library/Taps/alice/homebrew-tap'...
...
==> Installing my-script from alice/homebrew-tap
```

This is the most convenient method for users as it requires only one command.
It also trusts only the formula being installed. See [Tap Trust](Tap-Trust.md)
for more information.

### Manual tap installation

To install your tap without installing any formula at the same time, users can add it with the [`brew tap` command](Taps.md):

```console
# For GitHub repositories
$ brew tap user/repository

# For repositories hosted elsewhere
$ brew tap user/repo <URL>
```

Where `user` is your GitHub username, `repository` is your repository name, and `<URL>` is your Git clone URL for non-GitHub repositories.

After tapping, users can install your formulae either with:

- `brew install foo` if there's no core formula with the same name
- `brew install user/repository/foo` to avoid conflicts with core formulae

Non-official taps require explicit trust by default.
Trust only the formula when whole-tap trust is unnecessary:

```sh
brew trust --formula user/repository/foo
```

Use `brew trust --tap user/repository` only when every formula, cask and external command in the tap should be trusted.
See [Tap Trust](Tap-Trust.md) for the complete trust model.

## Maintaining a tap

A tap is just a Git repository so you don't have to do anything specific when making modifications, apart from committing and pushing your changes.

### Updating

Once your tap is installed, Homebrew will update it each time a user runs `brew update`. Outdated formulae will be upgraded when a user runs `brew upgrade`, like core formulae.

### Best practices

- **Keep your tap up to date**: Regularly update your formulae to the latest versions of the software you're packaging
- **Test your formulae**: Before pushing changes, test your formulae locally with `brew install --build-from-source user/repository/formula`
- **Use semantic versioning**: Tag your releases with version numbers (e.g. `1.0.0`) to make it easier for users to track changes
- **Provide clear documentation**: Include a `README` in your tap repository explaining what your formulae do and how to use them
- **Handle dependencies**: Make sure your formulae properly declare all dependencies using `depends_on`

### Troubleshooting

- **Formula not found after installation**: Make sure your formula file is in the correct location (`Formula/` subdirectory) and has the right file extension (`.rb`).
- **Installation fails**: Check that your formula's `url` and `sha256` values are correct. You can verify the SHA256 with:

  ```console
  curl -L <URL> | shasum -a 256
  ```

- **Tap not updating**: Users may need to run `brew update-reset "$(brew --repository user/repository)"` to reset their clone of your tap to its remote state.
  This discards uncommitted changes and commits on the branch being reset.
- **Conflicts with core formulae**: If your formula conflicts with a core formula, consider renaming it or making it [keg-only](FAQ.md#what-does-keg-only-mean).

## Casks

Casks can also be installed from a tap. Casks can be included in taps with formulae, or in a tap with just casks. Place any cask files you wish to make available in a `Casks` directory at the top level of your tap.

See [homebrew/cask](https://github.com/Homebrew/homebrew-cask) for an example of a tap with a `Casks` subdirectory.

### Naming

Unlike formulae, casks must have globally unique names to avoid clashes. This can be achieved by e.g. prepending the cask name with your GitHub username: `username-formula-name`.

## External commands

You can provide your tap users with custom `brew` commands by adding them in a `cmd` subdirectory. [Read more on external commands](External-Commands.md).

## Upstream taps

Some upstream software providers like to package their software in their own Homebrew tap. When their software is [eligible for Homebrew/homebrew-core](Acceptable-Formulae.md) we prefer to maintain software there for ease of updates, improved discoverability and use of tools such as [formulae.brew.sh](https://formulae.brew.sh/).

We are not willing to remove software packaged in Homebrew/homebrew-core in favour of an upstream tap. We are not willing to instruct users of our formulae to use an upstream tap instead. If upstream projects have issues with how Homebrew packages your software: please file issues (or, ideally, pull requests) to address these problems.

If you're an upstream developer or representative and want more context on why Homebrew handles this differently, please also read [Working with Homebrew as an Upstream Project](Working-with-Homebrew-as-an-Upstream-Project.md).

An upstream request alone is not enough of a reason to deprecate, disable or remove software. If our analytics show non-zero installs and our issue tracker is not receiving user reports that Homebrew's packaging is broken, we will generally keep the software in Homebrew/homebrew-core until there is a clearer technical, policy or project-wide reason to do otherwise.

There’s an increasing desire in commercial open source about “maintaining control” e.g. defining exactly what binaries are shipping to users. Not supporting users (or even software distributions) to build-from-source is antithetical to the values of open source. If you think Homebrew's perspective is annoying on this: try and see how Debian responds to requests to ship your binaries.
