# typed: strict
# frozen_string_literal: true

require "abstract_command"
require "formula_installer"
require "development_tools"
require "install"
require "install/fetch_result"
require "reinstall"
require "cask/utils"
require "cask/installer"
require "cask/reinstall"
require "upgrade"
require "api"
require "trust"

module Homebrew
  module Cmd
    class Reinstall < AbstractCommand
      cmd_args do
        description <<~EOS
          Uninstall and then reinstall a <formula> or <cask> using the same options it was
          originally installed with, plus any appended options specific to a <formula>.

          Homebrew upgrades outdated dependants and reinstalls those with broken library
          links. Set `HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK=1` to skip this check.

          Homebrew runs `brew cleanup` for the reinstalled packages and, every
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
               description: "Install without checking for previously installed keg-only or " \
                            "non-migrated versions."
        switch "-v", "--verbose",
               description: "Print the verification and post-install steps."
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
          [:switch, "-s", "--build-from-source", {
            description: "Compile <formula> from source even if a bottle is available.",
          }],
          [:switch, "-i", "--interactive", {
            description: "Download and patch <formula>, then open a shell. This allows the user to " \
                         "run `./configure --help` and otherwise determine how to turn the software " \
                         "package into a Homebrew package. If <formula> has a `fetch` block, first " \
                         "open a shell with network access after it runs.",
          }],
          [:switch, "--force-bottle", {
            description: "Install from a bottle if it exists for the current or newest version of " \
                         "macOS, even if it would not normally be used for installation.",
          }],
          [:switch, "--keep-tmp", {
            description: "Retain the temporary files created during installation.",
          }],
          [:switch, "--debug-symbols", {
            depends_on:  "--build-from-source",
            description: "Generate debug symbols on build. Source will be retained in a cache directory.",
          }],
          [:switch, "-g", "--git", {
            description: "Create a Git repository, useful for creating patches to the software.",
          }],
        ].each do |args|
          options = args.pop
          send(*args, **options)
          conflicts "--cask", args.last
        end
        formula_options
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

        conflicts "--build-from-source", "--force-bottle"
        conflicts "--ask", "--no-ask"
        conflicts "--force", "--adopt"

        named_args [:formula, :cask], min: 1
      end

      sig {
        params(casks: T::Array[Cask::Cask], fetched: T.nilable(Install::FetchResult))
          .returns(T::Array[Cask::Cask])
      }
      def reinstall_casks(casks, fetched)
        return [] if casks.empty?

        Cask::Reinstall.reinstall_casks(
          *casks,
          binaries:        args.binaries?,
          verbose:         args.verbose?,
          force:           args.force?,
          adopt:           args.adopt?,
          require_sha:     args.cask_require_sha?,
          skip_cask_deps:  args.skip_cask_deps?,
          zap:             args.zap?,
          skip_prefetch:   !fetched.nil?,
          download_queue:  nil,
          cask_installers: fetched&.cask_installers,
        )
      rescue => e
        ofail e
        []
      end
    end

    require_relative "reinstall/installation"
  end
end
