# typed: strict
# frozen_string_literal: true

require "abstract_command"
require "cask/config"
require "formula"
require "development_tools"
require "install/check"
require "trust"

module Homebrew
  module Cmd
    class InstallCmd < AbstractCommand
      cmd_args do
        description <<~EOS
          Install a <formula> or <cask>. Additional options specific to a <formula> may be
          appended to the command.

          Homebrew upgrades a named <formula> if it is already installed and outdated.
          Set `HOMEBREW_NO_INSTALL_UPGRADE=1` to skip this upgrade.

          Homebrew upgrades outdated dependants and reinstalls those with broken library
          links. Set `HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK=1` to skip this check.

          Homebrew runs `brew cleanup` for the installed packages and, every
          `$HOMEBREW_CLEANUP_PERIODIC_FULL_DAYS` days, for all packages.
          Set `HOMEBREW_NO_INSTALL_CLEANUP=1` to skip automatic cleanup.

          In a terminal, Homebrew asks for confirmation if the plan includes
          dependencies or dependants. It skips the prompt in non-interactive sessions.
        EOS
        switch "-d", "--debug",
               description: "If brewing fails, open an interactive debugging session with access to IRB " \
                            "or a shell inside the temporary build directory."
        switch "--display-times",
               description: "Print install times for each package at the end of the run.",
               env:         :display_install_times
        switch "-f", "--force",
               description: "Install formulae without checking for previously installed keg-only or " \
                            "non-migrated versions. When installing casks, overwrite existing files " \
                            "(binaries and symlinks are excluded, unless originally from the same cask)."
        switch "-v", "--verbose",
               description: "Print the verification and post-install steps."
        switch "-n", "--dry-run",
               description: "Show what would be installed without installing anything."
        switch "--as-dependency",
               description: "Install <formula> or <cask> as a dependency without marking it as installed on " \
                            "request. Previously requested packages retain their status."
        switch "--no-ask", "--yes", "-y",
               description: "Skip the confirmation prompt.",
               env:         :no_ask
        switch "--ask",
               description: "Ask for confirmation before proceeding.",
               env:         :ask,
               replacement: "the default behaviour",
               odisabled:   true
        [
          [:switch, "--formula", "--formulae", {
            description: "Treat all named arguments as formulae.",
          }],
          [:flag, "--env=", {
            description: "Disabled other than for internal Homebrew use.",
            hidden:      true,
          }],
          [:switch, "--ignore-dependencies", {
            description: "An unsupported Homebrew development option to skip installing any dependencies of any " \
                         "kind. If the dependencies are not already present, the formula will have issues. If " \
                         "you're not developing Homebrew, consider adjusting your PATH rather than using this " \
                         "option.",
          }],
          [:switch, "--only-dependencies", {
            description: "Install the dependencies with specified options but do not install the " \
                         "formula itself.",
          }],
          [:flag, "--cc=", {
            description: "Attempt to compile using the specified <compiler>, which should be the name of the " \
                         "compiler's executable, e.g. `gcc-9` for GCC 9. In order to use LLVM's clang, specify " \
                         "`llvm_clang`. To use the Apple-provided clang, specify `clang`. This option will only " \
                         "accept compilers that are provided by Homebrew or bundled with macOS. Please do not " \
                         "file issues if you encounter errors while using this option.",
          }],
          [:switch, "-s", "--build-from-source", {
            description: "Compile <formula> from source even if a bottle is provided. " \
                         "Dependencies will still be installed from bottles if they are available.",
          }],
          [:switch, "--force-bottle", {
            description: "Install from a bottle if it exists for the current or newest version of " \
                         "macOS, even if it would not normally be used for installation.",
          }],
          [:switch, "--include-test", {
            description: "Install testing dependencies required to run `brew test` <formula>.",
          }],
          [:switch, "--HEAD", {
            description: "If <formula> defines it, install the HEAD version, aka. main, trunk, unstable, master.",
          }],
          [:switch, "--fetch-HEAD", {
            description: "Fetch the upstream repository to detect if the HEAD installation of the " \
                         "formula is outdated. Otherwise, the repository's HEAD will only be checked for " \
                         "updates when a new stable or development version has been released.",
          }],
          [:switch, "--keep-tmp", {
            description: "Retain the temporary files created during installation.",
          }],
          [:switch, "--debug-symbols", {
            depends_on:  "--build-from-source",
            description: "Generate debug symbols on build. Source will be retained in a cache directory.",
          }],
          [:switch, "--build-bottle", {
            description: "Prepare the formula for eventual bottling during installation, skipping any " \
                         "post-install steps.",
          }],
          [:switch, "--skip-post-install", {
            description: "Install but skip any post-install steps.",
          }],
          [:switch, "--skip-link", {
            description: "Install but skip linking the keg into the prefix.",
          }],
          [:flag, "--bottle-arch=", {
            depends_on:  "--build-bottle",
            description: "Optimise bottles for the specified architecture rather than the oldest " \
                         "architecture supported by the version of macOS the bottles are built on.",
          }],
          [:switch, "-i", "--interactive", {
            description: "Download and patch <formula>, then open a shell. This allows the user to " \
                         "run `./configure --help` and otherwise determine how to turn the software " \
                         "package into a Homebrew package. If <formula> has a `fetch` block, first " \
                         "open a shell with network access after it runs.",
          }],
          [:switch, "-g", "--git", {
            description: "Create a Git repository, useful for creating patches to the software.",
          }],
          [:switch, "--overwrite", {
            description: "Delete files that already exist in the prefix while linking.",
          }],
        ].each do |args|
          options = args.pop
          send(*args, **options)
          conflicts "--cask", args.last
        end
        formula_options bottles: true
        [
          [:switch, "--cask", "--casks", {
            description: "Treat all named arguments as casks.",
          }],
          [:switch, "--[no-]binaries", {
            description: "Disable/enable linking of helper executables (default: enabled).",
            env:         :cask_opts_binaries,
          }],
          [:switch, "--require-sha", {
            description: "Require all casks to have a checksum.",
            env:         :cask_opts_require_sha,
          }],
          [:switch, "--adopt", {
            description: "Adopt existing artifacts in the destination that are identical to those being installed. " \
                         "Cannot be combined with `--force`.",
          }],
          [:switch, "--skip-cask-deps", {
            description: "Skip installing cask dependencies.",
          }],
          [:switch, "--zap", {
            description: "For use with `brew reinstall --cask`. Remove all files associated with a cask. " \
                         "*May remove files which are shared between applications.*",
          }],
        ].each do |args|
          options = args.pop
          send(*args, **options)
          conflicts "--formula", args.last
        end
        cask_options

        conflicts "--ignore-dependencies", "--only-dependencies"
        conflicts "--ask", "--no-ask"
        conflicts "--build-from-source", "--build-bottle", "--force-bottle"
        conflicts "--adopt", "--force"

        named_args [:formula, :cask], min: 1
      end

      sig {
        params(casks: T::Array[Cask::Cask])
          .returns([T::Array[Cask::Cask], T::Array[Cask::Cask], T::Array[Cask::Cask], T::Array[Cask::Cask]])
      }
      def plan_cask_installation(casks)
        return [[], [], [], []] if casks.empty?

        require "cask/installer"
        require "cask/upgrade"
        require "install"

        if args.dry_run?
          Install.print_dry_run_casks(casks, skip_cask_deps: args.skip_cask_deps?, include_installed: false)
          return [[], [], [], []]
        end

        installed_casks, new_casks = casks.partition(&:installed?)
        upgrade_casks = T.let([], T::Array[Cask::Cask])
        fetch_casks = if Homebrew::EnvConfig.no_install_upgrade?
          new_casks
        else
          upgrade_casks = Cask::Upgrade.outdated_casks(casks, args:, force: true, quiet: true)
          new_casks | upgrade_casks
        end
        Install.ask_casks fetch_casks, skip_cask_deps: args.skip_cask_deps? unless args.no_ask?

        [installed_casks, new_casks, upgrade_casks, fetch_casks]
      end
    end

    require_relative "install/installation"
    require_relative "install/installers"
    require_relative "install/resolution"
  end
end
