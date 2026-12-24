# typed: strict
# frozen_string_literal: true

require "api/env"
require "abstract_command"
require "bump"
require "bump_version_parser"
require "livecheck/livecheck"
require "release_cooldown"
require "semver"
require "utils/curl"
require "utils/github/actions"
require "utils/repology"

module Homebrew
  module DevCmd
    class Bump < AbstractCommand
      DEFAULT_CURL_ARGS = [
        "--compressed",
        "--location",
        "--max-redirs",
        "5",
        "--silent",
      ].freeze
      DEFAULT_CURL_OPTIONS = T.let({
        connect_timeout: 15,
        max_time:        55,
        timeout:         60,
        retries:         0,
      }.freeze, { connect_timeout: Integer, max_time: Integer, timeout: Integer, retries: Integer })
      MAX_CONSECUTIVE_GITHUB_API_ERRORS = 5
      MAX_GITHUB_API_RETRIES = 3
      PYPI_UNSTABLE_VERSION_REGEX = /^(?:\d+!)?\d+(?:\.\d+)*(?:a|b|rc)\d+|\.dev\d+$/i

      LIVECHECK_MESSAGE_REGEX = /^(?:error:|skipped|unable to get(?: throttled)? versions)/i
      NEWER_THAN_UPSTREAM_MSG = " (newer than upstream)"

      class ResourceVersionInfo < T::Struct
        const :name, String
        const :current_version, String
        const :latest_version, T.nilable(String)
        const :outdated, T::Boolean
        const :newer_than_upstream, T::Boolean
        const :error, T.nilable(String)
      end

      class VersionBumpInfo < T::Struct
        const :type, Symbol
        const :deprecated, T::Hash[Symbol, T::Boolean], default: {}
        const :multiple_versions, T::Hash[Symbol, T::Boolean], default: {}
        const :version_name, String
        const :current_version, BumpVersionParser
        const :new_version, BumpVersionParser
        const :resource_versions, T::Array[ResourceVersionInfo], default: []
        const :repology_latest, T.any(String, Version)
        const :newer_than_upstream, T::Hash[Symbol, T::Boolean], default: {}
        const :cooldown_skipped_versions, T::Hash[Symbol, Version], default: {}
        const :duplicate_pull_requests, T.nilable(T.any(T::Array[String], String))
        const :open_bump_pull_requests, T.nilable(T.any(T::Array[String], String))

        sig { params(type: Symbol).returns(String) }
        def version_notes(type)
          notes = +""
          notes << NEWER_THAN_UPSTREAM_MSG if newer_than_upstream[type]
          notes << " (deprecated)" if deprecated[type]
          notes
        end
      end

      cmd_args do
        description <<~EOS
          Displays out-of-date packages and the latest version available. If the
          returned current and livecheck versions differ or when querying specific
          packages, also displays whether a pull request has been opened with the URL.
        EOS
        switch "--full-name",
               description: "Print formulae/casks with fully-qualified names."
        switch "--no-pull-requests",
               description: "Do not retrieve pull requests from GitHub."
        switch "--auto",
               description: "Read the list of formulae/casks from the tap autobump list.",
               hidden:      true
        switch "--no-autobump",
               description: "Ignore formulae/casks in autobump list (official repositories only)."
        switch "--formula", "--formulae",
               description: "Check only formulae."
        switch "--cask", "--casks",
               description: "Check only casks."
        switch "--eval-all",
               description: "Evaluate all available formulae and casks.",
               env:         :eval_all,
               replacement: "the default trusted-tap behaviour",
               odisabled:   true
        switch "--repology",
               description: "Use Repology to check for outdated packages."
        flag   "--tap=",
               description: "Check formulae and casks within the given tap, specified as <user>`/`<repo>."
        switch "--installed",
               description: "Check formulae and casks that are currently installed."
        switch "--no-fork",
               # odeprecated: true,
               description: "Don't try to fork the repository."
        switch "--open-pr",
               # odeprecated: true,
               description: "Open a pull request for the new version if none have been opened yet."
        flag   "--write-pr-to=",
               description: "With `--formula` or `--cask`, write one JSON file per proposed pull request in " \
                            "<directory> for later publication."
        flag   "--prepare-prs=", hidden: true
        flag   "--commit-pr-from=", hidden: true
        switch "--sign-pr", hidden: true
        flag   "--start-with=",
               description: "Letter or word that the list of package results should alphabetically follow."
        switch "--bump-synced",
               description: "Bump additional formulae marked as synced with the given formulae."

        conflicts "--formula", "--cask"
        conflicts "--tap", "--installed"
        conflicts "--tap", "--no-autobump"
        conflicts "--installed", "--eval-all"
        conflicts "--installed", "--auto"
        conflicts "--no-pull-requests", "--open-pr"
        conflicts "--no-pull-requests", "--write-pr-to="
        conflicts "--open-pr", "--write-pr-to=", "--prepare-prs=", "--commit-pr-from=", "--sign-pr"

        named_args [:formula, :cask], without_api: true
      end

      sig { override.void }
      def run
        # Formulae and casks may share a name and therefore a proposal file.
        if args.write_pr_to && !args.formula? && !args.cask?
          raise UsageError, "`--write-pr-to` requires `--formula` or `--cask`."
        end

        if args.prepare_prs || args.commit_pr_from || args.sign_pr?
          autobump_tap = Tap.fetch(args.tap || (args.cask? ? "Homebrew/cask" : "Homebrew/core"))
          if (file = args.prepare_prs)
            return Homebrew::Bump.prepare_prs(file, autobump_tap, casks: args.cask?)
          elsif (file = args.commit_pr_from)
            raise UsageError, "Specify one prepared formula or cask." if args.named.size != 1

            Utils::GemSetup.install_bundler_gems!(groups: ["ast"])
            return Homebrew::API.with_no_api_env do
              Homebrew::Bump.commit_prepared_pr(file, args.named.fetch(0), autobump_tap, casks: args.cask?)
            end
          end

          return Homebrew::Bump.sign_pr(autobump_tap)
        end

        Utils::GemSetup.install_bundler_gems!(groups: ["livecheck"])

        Homebrew::API.with_no_api_env do
          excluded_autobump = []
          if args.no_autobump? && args.no_named?
            excluded_autobump.concat(autobumped_formulae_or_casks(CoreTap.instance)) if args.formula?
            excluded_autobump.concat(autobumped_formulae_or_casks(CoreCaskTap.instance, casks: true)) if args.cask?
          end

          formulae_and_casks = packages_to_bump

          if (start_with = args.start_with)
            formulae_and_casks.select! do |formula_or_cask|
              Utils.name_or_token(formula_or_cask).start_with?(start_with)
            end
          end

          formulae_and_casks = formulae_and_casks.sort_by do |formula_or_cask|
            Utils.name_or_token(formula_or_cask)
          end

          formulae_and_casks -= excluded_autobump

          if args.repology? && !Utils::Curl.curl_supports_tls13?
            begin
              Formula["curl"].ensure_installed!(reason: "Repology queries") unless HOMEBREW_BREWED_CURL_PATH.exist?
            rescue FormulaUnavailableError
              opoo "A newer `curl` is required for Repology queries."
            end
          end

          handle_formulae_and_casks(formulae_and_casks)
        end
      end

      sig { returns(T::Array[T.any(Formula, Cask::Cask)]) }
      def packages_to_bump
        if args.auto?
          raise UsageError, "`--formula` or `--cask` must be passed with `--auto`." if !args.formula? && !args.cask?

          tap_arg = args.tap
          raise UsageError, "`--tap=` must be passed with `--auto`." if tap_arg.blank?

          tap = Tap.fetch(tap_arg)
          autobump_list = tap.autobump
          what = args.cask? ? "casks" : "formulae"
          raise UsageError, "No autobumped #{what} found." if autobump_list.blank?

          # Only run bump on the first formula in each synced group
          if args.bump_synced? && args.formula?
            synced_formulae = Set.new(tap.synced_versions_formulae.flat_map { it.drop(1) })
          end

          autobump_list.filter_map do |name|
            qualified_name = "#{tap.name}/#{name}"
            next Cask::CaskLoader.load(qualified_name) if args.cask?
            next if synced_formulae&.include?(name)

            Formulary.factory(qualified_name)
          end
        elsif args.tap
          tap = Tap.fetch(args.tap)
          raise UsageError, "`--tap` requires `--auto` for official taps." if tap.official?

          formula_files = args.cask? ? [] : tap.formula_files
          cask_files = args.formula? ? [] : tap.cask_files
          formula_files.map { |path| Formulary.from_path(path) } +
            cask_files.map { |path| Cask::CaskLoader.from_path(path) }
        elsif args.installed?
          formulae = args.cask? ? [] : Formula.installed
          casks = args.formula? ? [] : Cask::Caskroom.casks
          formulae + casks
        elsif args.named.present?
          T.cast(args.named.to_formulae_and_casks_with_taps, T::Array[T.any(Formula, Cask::Cask)])
        else
          formulae = args.cask? ? [] : Formula.all
          casks = args.formula? ? [] : Cask::Cask.all
          formulae + casks
        end
      end
      private :packages_to_bump

      sig {
        params(formula_or_cask: T.any(Formula, Cask::Cask)).returns(T::Boolean)
      }
      def skip_ineligible_package!(formula_or_cask)
        disabled = DeprecateDisable.disabled_on_all_platforms?(formula_or_cask)
        if formula_or_cask.is_a?(Formula)
          skip = disabled || formula_or_cask.head_only?
          name = formula_or_cask.name
          formula_status = disabled ? "disabled" : "HEAD-only"
          text = "Formula is #{formula_status} so not accepting updates.\n"
        else
          version = formula_or_cask.version
          skip = disabled || version.nil? || version.latest?
          name = formula_or_cask.token
          text = if disabled
            "Cask is disabled so not accepting updates.\n"
          elsif version.nil?
            "Cask has no version for the current platform so `brew bump` cannot check it.\n"
          else
            "Cask uses `version :latest` so `brew bump` cannot check it.\n"
          end
        end
        if !skip && (tap = formula_or_cask.tap) && !tap.allow_bump?(name)
          skip = true
          text = "#{text.split.first} is autobumped so will have bump PRs opened by BrewTestBot every ~3 hours.\n"
        end
        return false unless skip

        ohai name
        puts text
        true
      end

      sig {
        params(
          formula_or_cask: T.any(Formula, Cask::Cask),
          repositories:    T::Array[T::Hash[String, T.untyped]],
        ).returns(VersionBumpInfo)
      }
      def retrieve_versions_by_arch(formula_or_cask:, repositories:)
        is_cask_with_blocks = formula_or_cask.is_a?(Cask::Cask) && formula_or_cask.on_system_blocks_exist?
        type, version_name = if formula_or_cask.is_a?(Formula)
          [:formula, "formula version:"]
        else
          [:cask, "cask version:   "]
        end

        deprecated = {}
        current_versions = {}
        new_versions = {}
        cooldown_skipped_versions = {}

        repology_latest = repositories.present? ? Repology.latest_version(repositories) : "not found"
        repology_latest_is_a_version = repology_latest.is_a?(Version)

        # When blocks are absent, arch is not relevant. For consistency, we
        # simulate the arm architecture.
        arch_options = is_cask_with_blocks ? OnSystem::ARCH_OPTIONS : [:arm]

        # If the cask restricts to specific architectures via
        # `depends_on arch:`, only simulate those architectures.
        if is_cask_with_blocks && formula_or_cask.is_a?(Cask::Cask)
          arch_deps = formula_or_cask.depends_on.arch
          if arch_deps.present?
            supported_archs = arch_deps.filter_map { |dep| dep[:type] } & arch_options
            arch_options = supported_archs if supported_archs.present?
          end
        end

        # Only resolve every platform for casks that already resolve to one version per operating system.
        # Casks with a shared version resolve versions by architecture only.
        platform_specific = false
        system_options = arch_options.map do |arch|
          [nil, arch, is_cask_with_blocks ? arch : :general]
        end
        if formula_or_cask.is_a?(Cask::Cask) && formula_or_cask.on_os_blocks_exist?
          current_os = Homebrew::SimulateSystem.current_os
          macos = if MacOSVersion::SYMBOLS.include?(current_os)
            current_os
          else
            MacOSVersion.new(HOMEBREW_MACOS_NEWEST_SUPPORTED).to_sym
          end
          systems = { macos:, linux: :linux }
          detected_versions = {}
          loaded_cask = formula_or_cask.refresh_copy
          detected_system_options = BumpVersionParser::VERSION_PLATFORMS.filter_map do |version_type, (system, arch)|
            os = systems.fetch(system)
            tag = Utils::Bottles::Tag.new(system: os, arch:)
            loaded_cask.refresh_for_tag(tag) do
              next if tag.macos? && !loaded_cask.supports_macos?
              next if tag.linux? && !loaded_cask.supports_linux?

              supported_archs = loaded_cask.depends_on.arch&.filter_map { |dep| dep[:type] }&.uniq
              next if supported_archs.present? && supported_archs.exclude?(arch)
              next unless (loaded_version = loaded_cask.version)

              detected_versions[version_type] = Version.new(loaded_version)
              [os, arch, version_type]
            end
          end
          macos_versions = detected_versions.values_at(:arm, :intel).compact.uniq
          linux_versions = detected_versions.values_at(:linux_arm, :linux_intel).compact.uniq
          if macos_versions.one? && linux_versions.one? && macos_versions != linux_versions
            platform_specific = true
            system_options = detected_system_options
          end
        end

        system_options.each do |os, arch, version_key|
          SimulateSystem.with(os:, arch:) do
            loaded_formula_or_cask = formula_or_cask.is_a?(Formula) ? formula_or_cask : formula_or_cask.refresh_copy
            current_version_value = case loaded_formula_or_cask
            when Formula
              loaded_formula_or_cask.stable&.version || raise("unexpected nil stable version")
            when Cask::Cask
              next unless (loaded_version = loaded_formula_or_cask.version)

              Version.new(loaded_version)
            end

            deprecated[version_key] = loaded_formula_or_cask.deprecated?

            livecheck_latest, cooldown_skipped = livecheck_result(loaded_formula_or_cask, current_version_value)
            cooldown_skipped_versions[version_key] = cooldown_skipped if cooldown_skipped
            repology = repology_latest if repology_latest_is_a_version && !loaded_formula_or_cask.livecheck_defined?
            new_version_value = upstream_version(formula_or_cask, current_version_value, livecheck_latest, repology)

            # Store old and new versions
            current_versions[version_key] = current_version_value
            new_versions[version_key] = new_version_value
          end
        end

        # Collapse identical platform results to `general`
        # only when every platform returned a result.
        if platform_specific
          [new_versions, cooldown_skipped_versions].each do |versions|
            values = versions.values.compact
            next if values.size != system_options.size || !values.uniq.one?

            versions.replace(general: values.first)
          end
        # Consolidate into a single general version when only one architecture
        # has a version or when the arm and intel versions are identical, as
        # happens with casks where only the checksums differ.
        elsif is_cask_with_blocks && current_versions.one?
          single_arch = current_versions.keys.fetch(0)
          current_versions = { general: current_versions[single_arch] }
          new_versions = { general: new_versions[single_arch] }
          cooldown_skipped_versions = { general: cooldown_skipped_versions[single_arch] }.compact
        else
          [current_versions, new_versions, cooldown_skipped_versions].each do |versions|
            next if versions[:arm].blank? || versions[:arm] != versions[:intel]

            versions.replace(general: versions[:arm])
          end
        end

        current_version = BumpVersionParser.new(general:     current_versions[:general],
                                                arm:         current_versions[:arm],
                                                intel:       current_versions[:intel],
                                                linux_arm:   current_versions[:linux_arm],
                                                linux_intel: current_versions[:linux_intel])

        begin
          new_version = BumpVersionParser.new(general:     new_versions[:general],
                                              arm:         new_versions[:arm],
                                              intel:       new_versions[:intel],
                                              linux_arm:   new_versions[:linux_arm],
                                              linux_intel: new_versions[:linux_intel])
        rescue
          # When livecheck fails, we fail gracefully. Otherwise VersionParser
          # will raise a usage error
          new_version = BumpVersionParser.new(general: "unable to get versions")
        end

        compare_versions(current_version, new_version, formula_or_cask) =>
          { multiple_versions:, newer_than_upstream: }
        if !multiple_versions[:current] && deprecated[:general].nil?
          deprecated = { general: deprecated.value?(true) }
        end

        # Collect resource version info for formulae with resources that have
        # explicit livecheck blocks, only when the formula has a newer version
        resource_versions =
          if formula_or_cask.is_a?(Formula) &&
             (new_version_general = new_version.general).is_a?(Version) &&
             (current_version_general = current_version.general) &&
             new_version_general > current_version_general
            collect_resource_versions(formula_or_cask, new_version_general.to_s)
          else
            []
          end

        if !args.no_pull_requests? &&
           !newer_than_upstream.all? { |_k, v| v == true }
          # Prefer ARM for the pull request version, matching bump-cask-pr.
          pull_request_version = [
            [new_version.arm, current_version.arm],
            [new_version.intel, current_version.intel],
            [new_version.linux_arm, current_version.linux_arm],
            [new_version.linux_intel, current_version.linux_intel],
            [new_version.general, current_version.general],
          ].find do |candidate, current|
            candidate && !message?(candidate) && candidate != current
          end&.first&.to_s

          if pull_request_version
            duplicate_pull_requests = retrieve_pull_requests(formula_or_cask, version: pull_request_version)

            open_bump_pull_requests = if duplicate_pull_requests.nil?
              retrieve_pull_requests(formula_or_cask, state: "open")
            end
          end
        end

        VersionBumpInfo.new(
          type:,
          deprecated:,
          multiple_versions:,
          version_name:,
          current_version:,
          new_version:,
          resource_versions:,
          repology_latest:,
          newer_than_upstream:,
          cooldown_skipped_versions:,
          duplicate_pull_requests:,
          open_bump_pull_requests:,
        )
      end

      sig {
        params(
          formula_or_cask: T.any(Formula, Cask::Cask),
          name:            String,
          repositories:    T::Array[T::Hash[String, T.untyped]],
          ambiguous_cask:  T::Boolean,
        ).void
      }
      def retrieve_and_display_info_and_open_pr(formula_or_cask, name, repositories, ambiguous_cask: false)
        version_info = retrieve_versions_by_arch(formula_or_cask:, repositories:)

        multiple_versions = version_info.multiple_versions
        current_version = version_info.current_version
        new_version = version_info.new_version
        repology_latest = version_info.repology_latest
        newer_than_upstream = version_info.newer_than_upstream
        cooldown_skipped_version = version_info.cooldown_skipped_versions.values.max
        duplicate_pull_requests = version_info.duplicate_pull_requests
        open_bump_pull_requests = version_info.open_bump_pull_requests

        versions_equal = (new_version == current_version)
        all_newer_than_upstream = newer_than_upstream.all? { |_k, v| v == true }

        title_name = ambiguous_cask ? "#{name} (cask)" : name
        title = if (repology_latest == current_version.general || !repology_latest.is_a?(Version)) && versions_equal
          if cooldown_skipped_version
            "#{title_name} #{Tty.yellow}has a new version in release cooldown#{Tty.reset}"
          else
            "#{title_name} #{Tty.green}is up to date#{Tty.reset}"
          end
        else
          title_name
        end

        # Conditionally format output based on type of formula_or_cask
        current_versions = if multiple_versions[:current] &&
                              (current_version.linux_arm || current_version.linux_intel)
          [:arm, :intel, :linux_arm, :linux_intel].filter_map do |type|
            version = current_version.public_send(type)
            next unless version

            architecture = type.to_s.tr("_", " ")
            "#{architecture}: #{version}#{version_info.version_notes(type)}"
          end.join("\n                          ")
        elsif multiple_versions[:current]
          arm_version = current_version.arm || current_version.general
          intel_version = current_version.intel || current_version.general
          "arm:   #{arm_version}#{version_info.version_notes(:arm)}" \
            "\n                          intel: #{intel_version}#{version_info.version_notes(:intel)}"
        else
          "#{current_version.general}#{version_info.version_notes(:general)}"
        end

        new_versions = if multiple_versions[:new] && (new_version.linux_arm || new_version.linux_intel)
          [:arm, :intel, :linux_arm, :linux_intel].filter_map do |type|
            version = new_version.public_send(type)
            next unless version

            architecture = type.to_s.tr("_", " ")
            "#{architecture}: #{version}"
          end.join("\n                          ")
        elsif multiple_versions[:new] && new_version.arm && new_version.intel
          "arm:   #{new_version.arm}
                          intel: #{new_version.intel}"
        else
          new_version.general
        end

        throttled = formula_or_cask.livecheck.throttle || formula_or_cask.livecheck.throttle_days
        latest_versions = if cooldown_skipped_version
          cooldown_days = Utils.pluralize("day", Homebrew::RELEASE_COOLDOWN_DAYS, include_count: true)
          "#{cooldown_skipped_version} (released less than #{cooldown_days} ago)"
        else
          throttle_note = throttled ? " (throttled)" : ""
          "#{new_versions}#{throttle_note}"
        end
        ohai title
        puts <<~EOS
          Current #{version_info.version_name}  #{current_versions}
          Latest livecheck version: #{latest_versions}
        EOS
        puts "Bump-ready version:       #{new_versions}" if cooldown_skipped_version
        puts <<~EOS unless skip_repology?(formula_or_cask)
          Latest Repology version:  #{repology_latest}
        EOS
        if formula_or_cask.is_a?(Formula) && formula_or_cask.synced_with_other_formulae?
          outdated_synced_formulae = synced_with(formula_or_cask, new_version.general)
          if !args.bump_synced? && outdated_synced_formulae.present?
            puts <<~EOS
              Version syncing:          #{title_name} version should be kept in sync with
                                        #{outdated_synced_formulae.join(", ")}.
            EOS
          end
        end

        # Display resource version info for formulae
        resource_versions = version_info.resource_versions
        puts "Resources with livecheck:" unless resource_versions.empty?
        resource_versions.each do |rv|
          status = if rv.latest_version.nil?
            "#{Tty.red}unable to get versions#{Tty.reset}"
          elsif rv.newer_than_upstream
            "#{Tty.red}#{rv.current_version}#{Tty.reset} -> #{rv.latest_version}#{NEWER_THAN_UPSTREAM_MSG}"
          elsif rv.outdated
            "#{rv.current_version} -> #{Tty.green}#{rv.latest_version}#{Tty.reset}"
          else
            "#{rv.current_version} -> #{rv.latest_version}"
          end
          puts "  #{rv.name}: #{status}"
          next unless (error = rv.error)

          GitHub::Actions.without_workflow_commands do
            puts Tty.strip_ansi(error).gsub(/^/, "    ")
          end
        end

        if !args.no_pull_requests? &&
           !message?(new_version.general) &&
           !versions_equal &&
           !all_newer_than_upstream
          if duplicate_pull_requests
            duplicate_pull_requests_text = duplicate_pull_requests
          elsif open_bump_pull_requests
            duplicate_pull_requests_text = "none"
            open_bump_pull_requests_text = open_bump_pull_requests
          else
            duplicate_pull_requests_text = "none"
            open_bump_pull_requests_text = "none"
          end

          puts "Duplicate pull requests:  #{duplicate_pull_requests_text}"
          puts "Open bump pull requests:  #{open_bump_pull_requests_text}" if open_bump_pull_requests_text
        end

        if (!args.open_pr? && !args.write_pr_to) ||
           message?(new_version.general) ||
           all_newer_than_upstream
          return
        end

        if GitHub.too_many_open_prs?(formula_or_cask.tap)
          odie "You have too many PRs open: close or merge some first!"
        end

        if repology_latest.is_a?(Version) &&
           current_version.general &&
           new_version.general &&
           repology_latest > current_version.general &&
           repology_latest > new_version.general &&
           formula_or_cask.livecheck_defined?
          puts "#{title_name} was not bumped to the Repology version because it has a `livecheck` block."
        end
        if new_version.blank? || versions_equal ||
           (!new_version.general.is_a?(Version) && !multiple_versions[:new])
          return
        end

        return if duplicate_pull_requests.present? || open_bump_pull_requests.present?

        version_args = version_args_for_bump(current_version:, new_version:, multiple_versions:, name:)
        return if version_args.blank?

        bump_pr_args = [
          "bump-#{version_info.type}-pr",
          formula_or_cask.full_name,
          *version_args,
          "--no-browse",
          "--message=Created by `brew bump`",
        ]

        bump_pr_args << "--write-pr-to=#{args.write_pr_to}" if args.write_pr_to
        bump_pr_args << "--no-fork" if args.no_fork?

        if args.bump_synced? && outdated_synced_formulae.present?
          bump_pr_args << "--bump-synced=#{outdated_synced_formulae.join(",")}"
        end

        # Pass all livecheck-checked resources to bump-formula-pr, including
        # up-to-date and failed ones, so it can track what was checked
        if version_info.type == :formula && !resource_versions.empty?
          require "json"
          resource_data = resource_versions.map do |rv|
            { name: rv.name, current_version: rv.current_version, latest_version: rv.latest_version }
          end
          bump_pr_args << "--resource-versions=#{resource_data.to_json}"
        end

        result = system HOMEBREW_BREW_FILE, *bump_pr_args
        Homebrew.failed = true unless result
      end

      sig {
        params(
          current_version:   BumpVersionParser,
          new_version:       BumpVersionParser,
          multiple_versions: T::Hash[Symbol, T::Boolean],
          name:              String,
        ).returns(T::Array[String])
      }
      def version_args_for_bump(current_version:, new_version:, multiple_versions:, name:)
        version_args = T.let([], T::Array[String])

        if multiple_versions[:new]
          (BumpVersionParser::VERSION_SYMBOLS - [:general]).each do |arch|
            new_arch_version = new_version.public_send(arch)
            next if new_arch_version.blank? || message?(new_arch_version)

            current_arch_version = if multiple_versions[:current]
              current_version.public_send(arch)
            else
              current_version.general
            end
            next if current_arch_version.blank? || new_arch_version <= current_arch_version

            arch_flag = arch.to_s.tr("_", "-")
            version_args << "--version-#{arch_flag}=#{new_arch_version}"
          end
        elsif multiple_versions[:current]
          if (new_version_general = new_version.general) && !message?(new_version_general)
            (BumpVersionParser::VERSION_SYMBOLS - [:general]).each do |arch|
              current_arch_version = current_version.public_send(arch)
              next if current_arch_version.blank? || new_version_general <= current_arch_version

              arch_flag = arch.to_s.tr("_", "-")
              version_args << "--version-#{arch_flag}=#{new_version_general}"
            end
          end

          opoo "`#{name}` needs to be manually updated using one version" if version_args.blank?
        elsif new_version.general
          version_args << "--version=#{new_version.general}"
        end

        version_args
      end

      sig {
        params(
          current_version: BumpVersionParser,
          new_version:     BumpVersionParser,
          formula_or_cask: T.any(Formula, Cask::Cask),
        ).returns(T::Hash[Symbol, T::Hash[Symbol, T::Boolean]])
      }
      def compare_versions(current_version, new_version, formula_or_cask)
        current_versions = {}
        new_versions = {}
        BumpVersionParser::VERSION_SYMBOLS.each do |type|
          current_version_value = current_version.public_send(type)
          if current_version_value
            current_versions[type] = Livecheck::LivecheckVersion.create(formula_or_cask, current_version_value)
          end

          new_version_value = new_version.public_send(type)
          if message?(new_version_value)
            # Store a string, so we can easily tell when a value is a message
            # rather than a version
            new_versions[type] = new_version_value.to_s
          elsif new_version_value
            new_versions[type] = Livecheck::LivecheckVersion.create(formula_or_cask, new_version_value)
          end
        end

        multiple_versions = {
          current: current_versions.length > 1,
          new:     new_versions.length > 1,
        }

        current_version_types = current_versions.keys
        new_version_types = new_versions.keys
        comparison_pairs = {}

        # Compare the same version types when shared by current/new versions
        (current_version_types & new_version_types).each do |type|
          comparison_pairs[type] = [current_versions[type], new_versions[type]]
        end

        # Compare current versions to `new_version.general` when the current
        # version differs by arch but the new version does not
        if multiple_versions[:current] && new_versions.key?(:general)
          (current_version_types - new_version_types).each do |type|
            comparison_pairs[type] ||= [current_versions[type], new_versions[:general]]
          end
        end

        # Compare `current_version.general` to the highest new version when the
        # current version does not differ by arch but the new version does
        if !comparison_pairs.key?(:general) &&
           current_versions.key?(:general) &&
           multiple_versions[:new]
          highest_new_version = (new_version_types - current_version_types).filter_map do |type|
            version = new_versions[type]
            next unless version.is_a?(Livecheck::LivecheckVersion)

            version
          end.max
          comparison_pairs[:general] = [current_versions[:general], highest_new_version]
        end

        newer_than_upstream = {}
        comparison_pairs.each do |version_type, (current_value, new_value)|
          newer_than_upstream[version_type] = if new_value.is_a?(Livecheck::LivecheckVersion)
            (current_value > new_value)
          else
            false
          end
        end

        { multiple_versions:, newer_than_upstream: }
      end

      sig { params(value: T.nilable(T.any(Version, Cask::DSL::Version, String))).returns(T::Boolean) }
      def message?(value)
        return false if !value.is_a?(Cask::DSL::Version) && !value.is_a?(String)

        value.match?(LIVECHECK_MESSAGE_REGEX)
      end

      sig { params(strategy: T.nilable(String), left: String, right: String).returns(T.nilable(Integer)) }
      def compare_versions_for_strategy(strategy, left, right)
        return Semver.compare(left, right) if strategy == "Npm"

        Version.new(left) <=> Version.new(right)
      end

      # Identifies the highest upstream version that has been released before
      # the cooldown interval.
      #
      # @param version_info the return hash from `Livecheck.latest_version`
      # @param current the current version
      sig {
        params(
          version_info: T::Hash[Symbol, T.untyped],
          current:      T.nilable(T.any(Version, Cask::DSL::Version)),
        ).returns(T.nilable(Version))
      }
      def version_with_cooldown(version_info, current = nil)
        return unless current

        latest_str = version_info[:latest_throttled] || version_info[:latest]
        latest = Version.new(latest_str) if latest_str
        return unless latest

        strategy = T.cast(version_info.dig(:meta, :strategy), T.nilable(String))
        return unless compare_versions_for_strategy(strategy, latest.to_s, current.to_s)&.positive?

        url = version_info.dig(:meta, :url, :strategy)
        original_url = version_info.dig(:meta, :url, :original)
        current_str = current.to_s
        # Each strategy lists `[version, publish time]` pairs, without yanked
        # releases or prereleases (unless the current version is one).
        releases = case strategy
        when "Crate"
          return if (content = cooldown_content(url, version_info[:content])).blank?

          current_is_prerelease = Semver.prerelease?(current_str)
          content.each_line.filter_map do |line|
            release = Homebrew::Livecheck::Strategy::Json.parse_json(line)
            next if release["yanked"]
            next if !current_is_prerelease && Semver.prerelease?(release["vers"])

            [release["vers"], release["pubtime"]]
          end
        when "Npm"
          return if (content = cooldown_content(url&.delete_suffix("/latest"))).blank?

          current_is_prerelease = Semver.prerelease?(current_str)
          json = Homebrew::Livecheck::Strategy::Json.parse_json(content)
          json["time"].to_h.except("created", "modified").reject do |version_str, _|
            !current_is_prerelease && Semver.prerelease?(version_str)
          end
        when "Pypi"
          suffix = Homebrew::Livecheck::Strategy::Pypi::URL_MATCH_REGEX.match(original_url.to_s)&.[](:suffix)
          return unless suffix
          return if (content = cooldown_content(url, version_info[:content])).blank?

          current_is_prerelease = current_str.match?(PYPI_UNSTABLE_VERSION_REGEX)
          json = Homebrew::Livecheck::Strategy::Json.parse_json(content)
          json["releases"].to_a.flat_map do |version_str, assets|
            next [] if !current_is_prerelease && version_str.match?(PYPI_UNSTABLE_VERSION_REGEX)

            assets.filter_map do |asset|
              [version_str, asset["upload_time_iso_8601"]] if !asset["yanked"] && asset["url"]&.end_with?(suffix)
            end
          end
        when "RubyGems"
          match = Homebrew::Livecheck::Strategy::RubyGems::URL_MATCH_REGEX.match(original_url.to_s)
          return unless match
          return if (content = cooldown_content(url&.sub(%r{/latest\.json\z}, ".json"))).blank?

          json = Homebrew::Livecheck::Strategy::Json.parse_json(content)
          return unless json.is_a?(Array)

          current_is_prerelease = Gem::Version.correct?(current_str) && Gem::Version.new(current_str).prerelease?
          json.filter_map do |release|
            next if release["platform"] != (match[:platform] || "ruby")
            next if release["prerelease"] && !current_is_prerelease

            [release["number"], release["created_at"]]
          end
        end
        return if releases.blank?

        latest_str = latest.to_s
        cooldown_interval = (DateTime.now - Homebrew::RELEASE_COOLDOWN_DAYS)
        cooldown_versions = releases.filter_map do |version_str, date_str|
          next unless date_str

          latest_comparison = compare_versions_for_strategy(strategy, version_str, latest_str)
          next if latest_comparison.nil? || latest_comparison.positive?

          current_comparison = compare_versions_for_strategy(strategy, version_str, current_str)
          next if current_comparison.nil? || current_comparison.negative?

          version_str if DateTime.parse(date_str) < cooldown_interval
        end
        cooldown_version = cooldown_versions.max do |left, right|
          compare_versions_for_strategy(strategy, left, right) || 0
        end
        # Keep the current version when every newer release is in cooldown.
        Version.new(cooldown_version || current_str)
      end

      sig {
        params(
          formula_or_cask: T.any(Formula, Cask::Cask),
          state:           T.nilable(String),
          version:         T.nilable(String),
        ).returns T.nilable(T.any(T::Array[String], String))
      }
      def retrieve_pull_requests(formula_or_cask, state: nil, version: nil)
        tap_remote_repo = formula_or_cask.tap&.remote_repository || formula_or_cask.tap&.full_name
        odie "unexpected nil tap remote repository" if tap_remote_repo.nil?

        # Pull request titles use the short name and the search is already scoped
        # to the tap's repository, so a fully-qualified name would never match.
        name = Livecheck.package_or_resource_name(formula_or_cask)

        pull_requests = begin
          GitHub.fetch_pull_requests(name, tap_remote_repo, state:, version:)
        rescue GitHub::API::ValidationFailedError => e
          odebug "Error fetching pull requests for #{formula_or_cask} #{name}: #{e}"
          nil
        end
        return if pull_requests.blank?

        # If a version is provided, we keep all matches in case a contributor has
        # opened a PR with a non-standard title, e.g. "<name>: update to <version>".
        # Otherwise, filter results to reduce false positives. The filter is still
        # loose enough to allow synced formulae, e.g. "<name> <n2> ... <version>",
        # and titles with parentheses, e.g. "<name> <version> (<extra-message>)"
        if version.blank?
          pull_requests.select! do |pr|
            (title = pr["title"]) && title.start_with?("#{name} ") && title.exclude?(": ")
          end
          return if pull_requests.blank?
        end

        pull_requests.map { |pr| "#{pr["title"]} (#{Formatter.url(pr["html_url"])})" }.join(", ")
      end

      private

      sig {
        params(package: T.any(Formula, Cask::Cask), current: Version, latest: T.nilable(T.any(Version, String)),
               repology: T.nilable(Version))
          .returns(T.nilable(T.any(Version, String)))
      }
      def upstream_version(package, current, latest, repology)
        if (latest.is_a?(Version) && Livecheck::LivecheckVersion.create(package, latest) >=
                                       Livecheck::LivecheckVersion.create(package, current)) ||
           current == "latest" || message?(latest)
          return latest if latest.present?
        elsif repology && repology > current
          return repology
        end

        # Fall back to the upstream version if there isn't a new version
        # value at this point, as this will allow us to surface an upstream
        # version that's lower than the current version.
        latest.is_a?(Version) ? latest : repology
      end

      # Returns release metadata already fetched by livecheck or fetches it.
      sig { params(url: T.nilable(String), content: T.nilable(String)).returns(T.nilable(String)) }
      def cooldown_content(url, content = nil)
        return content if content
        return unless url

        stdout, _stderr, status = Utils::Curl.curl_output(*Utils::Curl.curl_fail_with_body_args, *DEFAULT_CURL_ARGS,
                                                          url, **DEFAULT_CURL_OPTIONS).to_a
        stdout.scrub if status.success?
      end

      sig { params(formula_or_cask: T.any(Formula, Cask::Cask)).returns(T::Boolean) }
      def skip_repology?(formula_or_cask)
        return true unless args.repology?

        (ENV["CI"].present? && (args.open_pr? || args.write_pr_to.present?) && formula_or_cask.livecheck_defined?) ||
          (formula_or_cask.is_a?(Formula) && formula_or_cask.versioned_formula?)
      end

      sig { params(formulae_and_casks: T::Array[T.any(Formula, Cask::Cask)]).void }
      def handle_formulae_and_casks(formulae_and_casks)
        Livecheck.load_other_tap_strategies(formulae_and_casks)

        ambiguous_casks = []
        if !args.formula? && !args.cask?
          ambiguous_casks = formulae_and_casks
                            .group_by { |item| Livecheck.package_or_resource_name(item, full_name: true) }
                            .values
                            .select { |items| items.length > 1 }
                            .flatten
                            .grep(Cask::Cask)
        end

        ambiguous_names = []
        unless args.full_name?
          ambiguous_names = (formulae_and_casks - ambiguous_casks)
                            .group_by { |item| Livecheck.package_or_resource_name(item) }
                            .values
                            .select { |items| items.length > 1 }
                            .flatten
        end

        consecutive_github_api_errors = 0
        formulae_and_casks.each_with_index do |formula_or_cask, i|
          puts if i.positive?
          next if skip_ineligible_package!(formula_or_cask)

          use_full_name = args.full_name? || ambiguous_names.include?(formula_or_cask)
          name = Livecheck.package_or_resource_name(formula_or_cask, full_name: use_full_name)
          consecutive_github_api_errors = bump_package(
            formula_or_cask, name, ambiguous_cask:     ambiguous_casks.include?(formula_or_cask),
                                   consecutive_errors: consecutive_github_api_errors
          )
        end
      end

      sig {
        params(formula_or_cask: T.any(Formula, Cask::Cask), name: String, ambiguous_cask: T::Boolean,
               consecutive_errors: Integer)
          .returns(Integer)
      }
      def bump_package(formula_or_cask, name, ambiguous_cask:, consecutive_errors:)
        repository = if formula_or_cask.is_a?(Formula)
          Repology::HOMEBREW_CORE
        else
          Repology::HOMEBREW_CASK
        end

        package_data = Repology.single_package_query(name, repository:) unless skip_repology?(formula_or_cask)

        github_api_retries = 0
        # Proposals don't need the downloads, which would otherwise fill the disk.
        downloads = HOMEBREW_CACHE/"downloads"
        existing_downloads = downloads.glob("*") if args.write_pr_to
        begin
          retrieve_and_display_info_and_open_pr(
            formula_or_cask,
            name,
            package_data&.values&.first || [],
            ambiguous_cask:,
          )
          0
        rescue GitHub::API::RateLimitExceededError => e
          GitHub::API.sleep_for_rate_limit(e)
          retry
        rescue GitHub::API::AuthenticationFailedError
          # Retrying this for the remaining packages cannot succeed, so stop now.
          raise
        rescue GitHub::API::Error => e
          github_api_retries += 1
          if github_api_retries <= MAX_GITHUB_API_RETRIES
            Utils.exponential_backoff_sleep(github_api_retries) do |wait|
              onoe "#{name}: retrying in #{wait}s after a GitHub API error: #{e}"
            end
            retry
          end

          consecutive_errors += 1
          if consecutive_errors >= MAX_CONSECUTIVE_GITHUB_API_ERRORS
            odie "Aborting after #{consecutive_errors} consecutive GitHub API errors: #{e}"
          end

          onoe "#{name}: skipped after a GitHub API error: #{e}"
          consecutive_errors
        ensure
          (downloads.glob("*") - existing_downloads).each { FileUtils.rm_rf it } if existing_downloads
        end
      end

      # Returns the new version (or a message string) and the newest upstream
      # version skipped due to the release cooldown, if any.
      sig {
        params(
          formula_or_cask: T.any(Formula, Cask::Cask),
          current:         T.nilable(T.any(Version, Cask::DSL::Version)),
        ).returns([T.any(Version, String), T.nilable(Version)])
      }
      def livecheck_result(formula_or_cask, current)
        name = Livecheck.package_or_resource_name(formula_or_cask)

        referenced_formula_or_cask, = Livecheck.resolve_livecheck_reference(
          formula_or_cask,
          full_name: false,
          debug:     false,
        )

        # Check skip conditions for a referenced formula/cask
        if referenced_formula_or_cask
          skip_info = Livecheck::SkipConditions.referenced_skip_information(
            referenced_formula_or_cask,
            name,
            full_name: false,
          )
        end

        skip_info ||= Livecheck::SkipConditions.skip_information(
          formula_or_cask,
          full_name: false,
        )

        if skip_info
          skip_status = skip_info[:status]
          skip_messages = skip_info[:messages]
          skip_message = skip_messages.join("; ") if skip_messages.present?
          return "error: #{skip_message}", nil if skip_status == "error" && skip_message

          detail = skip_message || skip_status
          return "skipped - #{detail}", nil
        end

        version_info = Livecheck.latest_version(
          formula_or_cask,
          referenced_formula_or_cask:,
          json: true, full_name: false, verbose: true, debug: false
        )
        return "unable to get versions", nil if version_info.blank?

        # We ignore cooldown for patch-based throttle as we are replacing usage
        # with time-based throttle. Throttle rate and days are mutually exclusive.
        if version_info.key?(:latest_throttled)
          return "unable to get throttled versions", nil if version_info[:latest_throttled].nil?
          return Version.new(version_info[:latest_throttled]), nil if formula_or_cask.livecheck.throttle
        end

        latest = Version.new(version_info[:latest_throttled] || version_info[:latest])
        cooldown_version = version_with_cooldown(version_info, current)
        cooldown_skipped = if cooldown_version
          strategy = version_info.dig(:meta, :strategy)
          latest if compare_versions_for_strategy(strategy, cooldown_version.to_s, latest.to_s)&.negative?
        end
        [cooldown_version || latest, cooldown_skipped]
      rescue => e
        ["error: #{e}", nil]
      end

      sig {
        params(
          formula:                Formula,
          formula_latest_version: String,
        ).returns(T::Array[ResourceVersionInfo])
      }
      def collect_resource_versions(formula, formula_latest_version)
        resource_versions = []

        formula.resources.each do |resource|
          next unless resource.livecheck_defined?
          next if resource.livecheck.skip?

          # Resources that reference :parent track the formula version directly
          if resource.livecheck.formula == :parent
            current = resource.version.to_s
            resource_versions << ResourceVersionInfo.new(
              name:                resource.name,
              current_version:     current,
              latest_version:      formula_latest_version,
              outdated:            Version.new(current) < Version.new(formula_latest_version),
              newer_than_upstream: Version.new(current) > Version.new(formula_latest_version),
            )
            next
          end

          resource_info = Livecheck.resource_version(
            resource,
            formula_latest_version,
            json:      true,
            full_name: false,
            debug:     false,
            quiet:     true,
            verbose:   false,
          )

          if resource_info.empty? || resource_info[:status] == "error"
            resource_versions << ResourceVersionInfo.new(
              name:                resource.name,
              current_version:     resource.version.to_s,
              latest_version:      nil,
              outdated:            false,
              newer_than_upstream: false,
              error:               resource_info[:messages]&.map(&:strip)&.join("\n"),
            )
            next
          end

          version_info = resource_info[:version]
          next if version_info.blank?

          resource_versions << ResourceVersionInfo.new(
            name:                resource.name,
            current_version:     version_info[:current],
            latest_version:      version_info[:latest],
            outdated:            version_info[:outdated] == true,
            newer_than_upstream: version_info[:newer_than_upstream] == true,
          )
        end

        resource_versions
      end

      sig {
        params(
          formula:     Formula,
          new_version: T.nilable(T.any(Version, Cask::DSL::Version)),
        ).returns(T::Array[String])
      }
      def synced_with(formula, new_version)
        synced_with = []

        formula.tap&.synced_versions_formulae&.each do |synced_formulae|
          next unless synced_formulae.include?(formula.name)

          synced_formulae.each do |synced_formula|
            synced_formula = Formulary.factory(synced_formula)
            next if synced_formula == formula.name

            synced_with << synced_formula.name if synced_formula.version != new_version
          end
        end

        synced_with
      end

      sig { params(tap: Tap, casks: T::Boolean).returns(T::Array[T.any(Formula, Cask::Cask)]) }
      def autobumped_formulae_or_casks(tap, casks: false)
        autobump_list = tap.autobump
        autobump_list.map do |name|
          qualified_name = "#{tap.name}/#{name}"
          if casks
            Cask::CaskLoader.load(qualified_name)
          else
            Formulary.factory(qualified_name)
          end
        end
      end
    end
  end
end
