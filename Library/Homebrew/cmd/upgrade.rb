# typed: strict
# frozen_string_literal: true

require "abstract_command"
require "formula"
require "version_change"

module Homebrew
  module Cmd
    class UpgradeCmd < AbstractCommand
      autoload :FormulaeUpgradeContext, "cmd/upgrade/formulae_upgrade_context"

      class FinalUpgradeSummary < T::Struct
        prop :version_changes, T::Array[VersionChange], default: []
        prop :dependent_version_changes, T::Array[VersionChange], default: []
        prop :dependencies, T::Hash[Symbol, T::Array[VersionChange]], default: { install: [], upgrade: [] }
        prop :pinned_formulae, T::Array[VersionChange], default: []
        prop :pinned_formulae_if_upgrading, T::Array[VersionChange], default: []
        prop :pinned_casks, T::Array[VersionChange], default: []
        prop :deprecated, T::Array[String], default: []
        prop :disabled, T::Array[String], default: []
        prop :source_build_formulae, T::Array[String], default: []

        sig { returns(T::Array[VersionChange]) }
        def all_version_changes = version_changes | dependent_version_changes

        sig { returns(T::Boolean) }
        def empty?
          version_changes.empty? && dependent_version_changes.empty? &&
            pinned_formulae.empty? && pinned_casks.empty? &&
            deprecated.empty? && disabled.empty? && source_build_formulae.empty?
        end

        sig { returns(T::Array[VersionChange]) }
        def pinned_version_changes
          formulae = pinned_formulae.uniq
          formulae |= pinned_formulae_if_upgrading if all_version_changes.any? || pinned_casks.any?
          formula_names = formulae.map(&:name)
          casks = pinned_casks.uniq.map do |change|
            next change if formula_names.exclude?(change.name)

            VersionChange.new(name: "#{change.name} (cask)", new_version: change.new_version)
          end
          formulae + casks
        end
      end

      cmd_args do
        description <<~EOS
          Upgrade outdated, unpinned packages using their original installation options
          and any additional formula options. Specify <formula> or <cask> names to limit
          the upgrade to those packages. See `pin` and `unpin`.

          Homebrew upgrades outdated dependants and reinstalls those with broken library
          links. Set `HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK=1` to skip this check.

          Homebrew runs `brew cleanup` for the upgraded packages and, every
          `$HOMEBREW_CLEANUP_PERIODIC_FULL_DAYS` days, for all packages.
          Set `HOMEBREW_NO_INSTALL_CLEANUP=1` to skip automatic cleanup.

          In a terminal, Homebrew asks for confirmation if the plan includes packages
          you did not name. With no names, it asks before any upgrades.
          It skips the prompt in non-interactive sessions.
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
               description: "Show what would be upgraded without upgrading anything."
        flag   "--minimum-version=", "--min-version=",
               description: "Only upgrade a named formula or cask with an installed version below the given " \
                            "minimum version."
        switch "--vulnerable",
               description: "Only select outdated formulae with open vulnerabilities from OSV.dev. " \
                            "Stop if any candidate cannot be reliably scanned. Implies `--formula`; " \
                            "dependencies and dependants may also be upgraded. " \
                            "The available version is not guaranteed to fix every finding."
        flag   "--severity=",
               depends_on:  "--vulnerable",
               description: "Only select findings at or above `low`, `medium`, `high` or `critical`."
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
            description: "Treat all named arguments as formulae. If no named arguments " \
                         "are specified, upgrade only outdated formulae.",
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
          [:switch, "--overwrite", {
            description: "Delete files that already exist in the prefix while linking.",
          }],
        ].each do |args|
          options = args.pop
          send(*args, **options)
          conflicts "--cask", args.last
        end
        formula_options
        [
          [:switch, "--cask", "--casks", {
            description: "Treat all named arguments as casks. If no named arguments " \
                         "are specified, upgrade only outdated casks.",
          }],
          [:switch, "--skip-cask-deps", {
            description: "Skip installing cask dependencies.",
          }],
          [:switch, "--no-quit", {
            description: "Prevent running cask applications from being quit during upgrade.",
            env:         :no_upgrade_quit_casks,
          }],
          [:switch, "-g", "--greedy", {
            description: "Also include casks with `version :latest` and `auto_updates true` casks " \
                         "that would otherwise be skipped.",
            env:         :upgrade_greedy,
          }],
          [:switch, "--greedy-latest", {
            description: "Also include casks with `version :latest`.",
          }],
          [:switch, "--greedy-auto-updates", {
            description: "Also include `auto_updates true` casks that would otherwise be skipped.",
          }],
          [:switch, "--[no-]binaries", {
            description: "Disable/enable linking of helper executables (default: enabled).",
            env:         :cask_opts_binaries,
          }],
          [:switch, "--require-sha", {
            description: "Require all casks to have a checksum.",
            env:         :cask_opts_require_sha,
          }],
        ].each do |args|
          options = args.pop
          send(*args, **options)
          conflicts "--formula", args.last
        end
        cask_options

        conflicts "--build-from-source", "--force-bottle"
        conflicts "--ask", "--no-ask"
        conflicts "--vulnerable", "--cask"

        named_args [:installed_formula, :installed_cask]
      end

      sig { override.params(argv: T::Array[String], formula: T.nilable(Formula)).void }
      def initialize(argv = ARGV.freeze, formula: nil)
        super

        require "formula_installer"
        require "install"
        require "upgrade"
        require "cask/download"
        require "cask/installer"
        require "cask/utils"
        require "cask/upgrade"
        require "api"
        require "reinstall"
        require "minimum_version"
        require "trust"

        @ask_prompt_required = T.let(false, T::Boolean)
        @upgraded_formulae = T.let([], T::Array[Formula])
        @upgraded_casks = T.let([], T::Array[Cask::Cask])
        @displayed_upgrade_summary_sections = T.let({}, T::Hash[String, T::Array[T.any(String, VersionChange)]])
        @initial_package_count = T.let(Homebrew.messages.package_count, Integer)
      end

      sig { params(formulae: T.nilable(T::Array[Formula]), casks: T.nilable(T::Array[Cask::Cask])).returns(T::Array[String]) }
      def preview_upgrades(formulae, casks)
        upgrade_outdated_formulae!(formulae, dry_run: true, show_upgrade_summary: false) if formulae
        if casks
          upgrade_outdated_casks!(casks, dry_run: true, skip_prefetch: false, show_upgrade_summary: false,
                                         download_queue: nil)
        end

        planned_fetch_names = final_upgrade_summary.all_version_changes.map(&:name)
        if Install.ask_prompt_needed?(
          planned_names:   planned_fetch_names.map do |planned_name|
            formulae&.find { |formula| formula.full_specified_name == planned_name }&.full_name || planned_name
          end,
          requested_names: args.named,
          force:           @ask_prompt_required,
          named:           args.named.present?,
        )
          show_final_upgrade_summary(dry_run: true, show_upgrade_summary: true)
          Install.ask(action: "upgrade")
        end
        planned_fetch_names
      end
    end

    require_relative "upgrade/workflow"
    require_relative "upgrade/selection"
    require_relative "upgrade/summary"
    require_relative "upgrade/versions"
    require_relative "upgrade/formulae"
    require_relative "upgrade/casks"
  end
end
