---
last_review_date: "2026-07-18"
---

# Reproducible Builds

The Homebrew build environment is designed with [reproducible builds](https://reproducible-builds.org/) as a goal where possible. Some convenience tools are also available to formula authors to help achieve deterministic builds.

## Date and time

Some build tools embed or record the time at which the build occurs. This can cause build artifacts to differ between repeated builds of the same sources. To avoid this issue, the Homebrew build environment sets the [`SOURCE_DATE_EPOCH` environment variable](https://reproducible-builds.org/docs/source-date-epoch/) to the modification time of the source code for tools that consume it.

In cases where a build time must be manually set, `time` is a Ruby `Time` object containing the same timestamp as the `SOURCE_DATE_EPOCH` environment variable.
Methods provided by Ruby on `Time` objects can then be used to format this time into the desired format.

```ruby
def install
  system "make", "install",
         "VERSION=#{version}",
         "DATE=#{time.iso8601}",
         "PREFIX=#{prefix}"
end
```

Use `time.iso8601` or `time.strftime` when upstream's build interface requires a formatted timestamp.

## Reproducible gzip compression

Some formulae may create gzip-compressed files during their build process (for example, compressing manpages or other data files). Build machines may provide different implementations of the `gzip` utility, and by default `gzip` will record the modification time of the file being compressed, which usually varies depending on the build time. Thus, relying on the build machine's `gzip` utility will usually result in non-reproducible outputs being part of the build.

To avoid this issue, Homebrew provides the `Utils::Gzip.compress` helper function for situations where reproducible `gzip` compression is needed. This function accepts one or more paths to be compressed and places the compressed files next to the original with a `.gz` suffix, just like the `gzip` utility does. It also returns an array of `Pathname` objects which can be consumed by other methods.

```ruby
def install
  system "make", "install"
  man1.install Utils::Gzip.compress("mycommand.1")
end
```

```ruby
def install
  system "make", "install"
  (pkgshare/"data").install Utils::Gzip.compress(*Dir["#{buildpath}/path/to/some/folder/contents/*"])
end
```

Pass one path or multiple paths to the same helper rather than invoking the host's `gzip` directly.

## Network access

Network access during a build can make the build non-reproducible and hide undeclared dependencies.
By default, Homebrew allows network access in the `build`, `postinstall` and `test` phases of a formula.
This behaviour may be changed to deny network access by default in a future release.
Use the following DSL methods to change this default.
The valid phases are `:build`, `:test` and `:postinstall`.

To deny network access in all phases:

```ruby
deny_network_access!
```

To deny network access only in the build phase:

```ruby
deny_network_access! :build
```

To allow network access only in the build and test phases:

```ruby
allow_network_access! [:build, :test]
```

When a package manager downloads dependencies during `install`, put those downloads in a [`fetch` block](Formula-Cookbook.md#fetching-dependencies-before-building).
The `fetch` block runs with network access after Homebrew unpacks and patches the source.
When a formula defines `fetch`, Homebrew denies network access in the following `install` phase.
Network denial depends on sandbox support: without a sandbox, or on a Linux kernel whose Landlock version cannot deny all network access, `install` can still reach the network.
Use the offline mode of the package manager so that `install` also works when network denial is active.
See [Language-Specific Formulae](Language-Specific-Formulae.md) for examples, and for dependencies that must be declared as resources rather than downloaded in `fetch`.

Users can override the formula settings with the `HOMEBREW_FORMULA_BUILD_NETWORK`, `HOMEBREW_FORMULA_POSTINSTALL_NETWORK` and `HOMEBREW_FORMULA_TEST_NETWORK` environment variables.
Valid values for these variables are `allow` and `deny`.
When a formula defines `fetch`, `HOMEBREW_FORMULA_BUILD_NETWORK` and the build setting from `allow_network_access!` or `deny_network_access!` have no effect: the `fetch` phase has network access and the `install` phase denies network access when the sandbox enforces denial.

## Relocatability

Some formulae or build tools record paths specific to the build environment in configuration files or in binaries. When building redistributable bottles, Homebrew searches through the built files and replaces paths to common Homebrew locations, such as the Homebrew prefix and the Cellar, with a placeholder like `@@HOMEBREW_PREFIX@@` or `@@HOMEBREW_CELLAR@@`. When bottles are installed, Homebrew expands these placeholders to the respective paths on the end user's machine.

This allows for some bottles to be used by users that may have Homebrew installed in a non-default prefix. It also results in bit-for-bit identical bottles between platforms where the location of Homebrew is the only difference.

This search and replace process occurs automatically and does not require any additional action from formula authors to use it.
