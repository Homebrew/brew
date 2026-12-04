# typed: strict
# frozen_string_literal: true

require "utils/browser"
require "utils/info_display"

require "abstract_command"
require "caveats"
require "options"
require "formula"
require "formula_pin"
require "keg"
require "tab"
require "json"
require "cask/cask_base"
require "cask/caskroom"
require "utils/spdx"
require "utils/analytics"
require "deprecate_disable"
require "api"

module Homebrew
  module Cmd
    class Info < AbstractCommand
      extend ::Utils::Output::Mixin
      extend T::Generic
      extend Cacheable

      Cache = type_template { { fixed: T::Hash[Symbol, T::Array[Keg]] } }

      class NameSize < T::Struct
        const :name, String
        const :size, Integer
      end
      private_constant :NameSize

      VALID_DAYS = %w[30 90 365].freeze
      VALID_FORMULA_CATEGORIES = %w[install install-on-request build-error].freeze
      valid_categories = (VALID_FORMULA_CATEGORIES + %w[cask-install os-version])
      VALID_CATEGORIES = T.let(valid_categories.freeze, T::Array[String])

      cmd_args do
        description <<~EOS
          Display brief statistics for your Homebrew installation.
          If a <formula> or <cask> is provided, show summary of information about it.
        EOS
        switch "--analytics",
               description: "List global Homebrew analytics data or, if specified, installation and " \
                            "build error data for <formula> (provided neither `$HOMEBREW_NO_ANALYTICS` " \
                            "nor `$HOMEBREW_NO_GITHUB_API` are set)."
        flag   "--days=",
               depends_on:  "--analytics",
               description: "How many days of analytics data to retrieve. " \
                            "The value for <days> must be `30`, `90` or `365`. The default is `30`."
        flag   "--category=",
               depends_on:  "--analytics",
               description: "Which type of analytics data to retrieve. " \
                            "The value for <category> must be `install`, `install-on-request` or `build-error`; " \
                            "`cask-install` or `os-version` may be specified if <formula> is not. " \
                            "The default is `install`."
        switch "--github-packages-downloads",
               description: "Scrape GitHub Packages download counts from HTML for a core formula.",
               hidden:      true
        switch "--github",
               description: "Open the GitHub source page for <formula> and <cask> in a browser. " \
                            "To view the history locally: `brew log -p` <formula> or <cask>"
        switch "--fetch-manifest",
               description: "Fetch GitHub Packages manifest for extra information when <formula> is not installed.",
               odisabled:   true
        flag   "--json",
               description: "Print a JSON representation. Currently the default value for <version> is `v1`." \
                            "`v1` is valid for <formula> only. `v2` is valid for both <formula> and <cask>." \
                            "See the docs for examples of using the JSON output: <https://docs.brew.sh/Querying-Brew>"
        switch "--installed",
               description: "Output a human-readable inventory of installed formulae and casks. If `--json` is " \
                            "passed, print JSON for installed formulae and, with `--json=v2`, installed casks."
        switch "--eval-all",
               depends_on:  "--json",
               description: "Evaluate all available formulae and casks, whether installed or not, to print their " \
                            "JSON.",
               env:         :eval_all,
               replacement: "the default trusted-tap behaviour",
               odisabled:   true
        switch "--variations",
               depends_on:  "--json",
               description: "Include the variations hash in each formula's JSON output."
        switch "-v", "--verbose",
               description: "Show more verbose data for <formula>, or full information with `--installed`."
        switch "--formula", "--formulae",
               description: "Treat all named arguments as formulae."
        switch "--cask", "--casks",
               description: "Treat all named arguments as casks."
        switch "--sizes",
               description: "Show the size of installed formulae and casks."

        conflicts "--installed", "--eval-all"
        conflicts "--formula", "--cask"
        conflicts "--fetch-manifest", "--cask"
        conflicts "--fetch-manifest", "--json"

        named_args [:formula, :cask]
      end

      sig { override.void }
      def run
        if args.sizes?
          if args.no_named?
            print_sizes
          else
            formulae, casks = args.named.to_formulae_to_casks(method: :resolve_cask)
            formulae = T.cast(formulae, T::Array[Formula])
            print_sizes(formulae:, casks:)
          end
        elsif args.analytics?
          if args.days.present? && VALID_DAYS.exclude?(args.days)
            raise UsageError, "`--days` must be one of #{VALID_DAYS.join(", ")}."
          end

          if args.category.present?
            if args.named.present? && VALID_FORMULA_CATEGORIES.exclude?(args.category)
              raise UsageError,
                    "`--category` must be one of #{VALID_FORMULA_CATEGORIES.join(", ")} when querying formulae."
            end

            unless VALID_CATEGORIES.include?(args.category)
              raise UsageError, "`--category` must be one of #{VALID_CATEGORIES.join(", ")}."
            end
          end

          print_analytics
        elsif (json = args.json)
          print_json(json, args.no_named? && !args.installed?)
        elsif args.installed?
          [
            *(args.cask? ? [] : Formula.installed.sort),
            *(args.formula? ? [] : Cask::Caskroom.casks.sort_by(&:full_name)),
          ].each_with_index do |formula_or_cask, i|
            puts unless i.zero?

            info_formula_or_cask(formula_or_cask, quiet: !args.verbose?)
          end
        elsif args.github?
          raise FormulaOrCaskUnspecifiedError if args.no_named?

          Utils::Browser.open(*args.named.to_formulae_and_casks(method: :resolve_cask).map do |formula_keg_or_cask|
            formula_or_cask = T.cast(formula_keg_or_cask, T.any(Formula, Cask::Cask))
            github_info(formula_or_cask)
          end)
        elsif args.no_named?
          print_statistics
        else
          print_info(quiet: args.quiet?)
        end
      end

      sig { params(remote: String, path: String).returns(String) }
      def github_remote_path(remote, path)
        if remote =~ %r{^(?:https?://|git(?:@|://))github\.com[:/](.+)/(.+?)(?:\.git)?$}
          "https://github.com/#{Regexp.last_match(1)}/#{Regexp.last_match(2)}/blob/HEAD/#{path}"
        else
          "#{remote}/#{path}"
        end
      end

      sig { params(names: T::Array[String], build: T::Boolean).returns(T::Array[String]) }
      def self.installed_dependent_names(names, build: false)
        installed_kegs = cache[:installed_kegs] ||= Formula.racks.filter_map do |rack|
          keg = Keg.from_rack(rack)
          keg if keg && (keg/AbstractTab::FILENAME).file?
        rescue JSON::ParserError
          nil
        end
        installed_kegs.filter_map do |keg|
          # Only kegs built from source need their build dependencies again.
          next if build && keg.tab.poured_from_bottle

          dependency_names = if build
            keg.to_formula.deps.select(&:build?).map(&:name)
          elsif (tab_dependencies = keg.runtime_dependencies)
            # Loading every installed formula is slow, so read the receipt's list.
            tab_dependencies.filter_map { it["full_name"] }
          else
            keg.to_formula.runtime_dependencies(keg:).map(&:name)
          end
          keg.name if dependency_names.any? { names.include?(Utils.name_from_full_name(it)) }
        rescue FormulaUnavailableError, TapFormulaAmbiguityError, Homebrew::UntrustedTapError,
               JSON::ParserError
          nil
        end.sort.uniq
      end

      sig { params(quiet: T::Boolean).void }
      def print_info(quiet: false)
        objects = args.named.to_formulae_and_casks_and_unavailable(method: :resolve_cask, uniq: false)
        user_qualified = args.named.downcased_unique_named.map { |name| name.include?("/") }

        resolved = user_qualified.zip(objects).map do |qualified, obj|
          if obj.is_a?(Formula)
            display_resolution(obj, user_qualified: qualified)
          else
            [obj, nil]
          end
        end

        resolved.uniq! do |obj, _shadowed_by|
          case obj
          when Formula, Cask::Cask then obj.full_name
          else obj
          end
        end

        resolved.each_with_index do |(obj, shadowed_by), i|
          puts unless i.zero?

          if obj.is_a?(FormulaOrCaskUnavailableError)
            # The formula/cask could not be found
            ofail obj.message
            # No formula with this name, try a missing formula lookup
            require "missing_formula"
            if (reason = MissingFormula.reason(obj.name, show_info: true))
              $stderr.puts reason
            end
          elsif obj.is_a?(Formula) || obj.is_a?(Cask::Cask)
            info_formula_or_cask(obj, quiet:, shadowed_by:)
          end
        end
      end

      sig { params(formula_or_cask: T.any(Formula, Cask::Cask), qualified_inputs: T::Set[String]).returns(T::Boolean) }
      def formula_qualified_by_user?(formula_or_cask, qualified_inputs)
        return false if qualified_inputs.empty?

        [formula_or_cask.full_name, Utils.fully_qualified_name(formula_or_cask)].any? do |name|
          qualified_inputs.include?(name.downcase)
        end
      end

      sig { params(formula: Formula).returns([Formula, T.nilable(Tap)]) }
      def installed_resolution(formula)
        keg = formula.installed_kegs.last
        return [formula, nil] if keg.nil?

        installed_tap = keg.tab.tap
        return [formula, nil] if installed_tap.nil? || installed_tap == formula.tap

        [Formulary.factory("#{installed_tap}/#{keg.name}"), formula.tap]
      rescue FormulaUnavailableError, TapFormulaAmbiguityError
        [formula, nil]
      end

      sig { params(formula_or_cask: T.any(Formula, Cask::Cask)).returns(String) }
      def github_info(formula_or_cask)
        tap = T.let(nil, T.nilable(Tap))
        path = case formula_or_cask
        when Formula
          formula = formula_or_cask
          tap = formula.tap
          return formula.path.to_s if tap.blank? || tap.remote.blank?
          # The formula file may live outside the tap (e.g. loaded from a keg's
          # `.brew/` directory after the formula was removed from its tap), in
          # which case there is no meaningful upstream URL to link to.
          return formula.path.to_s unless formula.path.to_s.start_with?("#{tap.path}/")

          relative_path = formula.path.relative_path_from(tap.path)
          unless formula.loaded_from_api?
            @tracked_files ||= T.let({}, T.nilable(T::Hash[Tap, T::Set[String]]))
            @tracked_files[tap] ||= Utils.popen_read(Utils::Git.git, "-C", tap.path, "ls-files",
                                                     "-z").split("\0").to_set
            if @tracked_files.fetch(tap).exclude?(relative_path.to_s)
              installed_path = formula.opt_prefix/".brew/#{formula.name}.rb"
              return installed_path.to_s if installed_path.file? && Tab.for_keg(formula.opt_prefix).tap == tap

              return formula.path.to_s
            end
          end

          relative_path
        when Cask::Cask
          cask = formula_or_cask
          tap = cask.tap
          return cask.sourcefile_path.to_s if tap.blank? || tap.remote.blank?

          sourcefile_path = cask.sourcefile_path
          if !sourcefile_path || sourcefile_path.extname != ".rb"
            return "#{tap.default_remote}/blob/HEAD/#{tap.relative_cask_path(cask.token)}"
          end

          return sourcefile_path.to_s unless sourcefile_path.to_s.start_with?("#{tap.path}/")

          sourcefile_path.relative_path_from(tap.path)
        end

        remote = tap.remote
        raise "unexpected nil tap.remote" unless remote

        github_remote_path(remote, path.to_s)
      end

      sig { params(formula: Formula).void }
      def info_formula_summary(formula)
        kegs = formula.installed_kegs
        tab = Tab.for_formula(formula)
        version = kegs.sort_by(&:scheme_and_version)
                      .map { |keg| keg.version.to_s }
                      .join(", ")
        version = "-" if version.blank?

        puts oh1_title(info_summary_title(formula.full_name, formula.desc, installed: kegs.any?))
        if kegs.empty?
          puts "Formula from #{github_info(formula)}"
          puts "Not installed"
        else
          source = formula.tap&.name ||
                   T.cast(tab.source["tap"], T.nilable(String)) ||
                   T.cast(tab.source["path"], T.nilable(String)) ||
                   github_info(formula)
          puts "Formula from #{source}"
          puts Utils::InfoDisplay.installation_summary(version, tab)
        end
      end

      sig { params(formula: Formula, shadowed_by: T.nilable(Tap)).void }
      def info_formula(formula, shadowed_by: nil)
        args = self.args
        verbose = args.verbose?
        tap = formula.tap
        shadowing_formula = shadowing_installed_formula(formula)
        kegs = shadowing_formula ? [] : formula.installed_kegs
        installed = kegs.any?
        outdated = installed && formula.outdated?

        stable = formula.stable
        stable_version = (outdated ? formula.pkg_version : stable.version).to_s if stable
        bottled = stable.present? && stable.bottled? && formula.pour_bottle?
        missing_libraries, missing_library_deps = if installed
          formula.missing_library_linkage
        else
          [[], Set.new]
        end
        installed_version = if outdated
          (formula.linked_version || kegs.max_by(&:scheme_and_version)&.version).to_s
        end
        title_name = if shadowing_formula && tap
          Utils.fully_qualified_name(formula)
        elsif shadowed_by
          formula.name
        else
          formula.full_name
        end

        heads, versioned = kegs.partition { |keg| keg.version.head? }
        kegs = [
          *heads.sort_by { |keg| -keg.tab.time.to_i },
          *versioned.sort_by(&:scheme_and_version),
        ]
        if kegs.empty?
          installation_status = ["Not installed"]
          if (bottle = formula.bottle)
            begin
              bottle.fetch_tab(quiet: !args.debug?) if verbose
              bottle_size = bottle.bottle_size
              installed_size = bottle.installed_size
              installation_status << "Bottle Size: #{Formatter.disk_usage_readable(bottle_size)}" if bottle_size
              if installed_size
                installation_status << "Installed Size: #{Formatter.disk_usage_readable(installed_size)}"
              end
            rescue RuntimeError => e
              odebug e
            end
          end
        else
          installation_status = [Utils::InfoDisplay.installation_status(Tab.for_formula(formula))]
        end

        installed_conflicts, conflicts = formula_conflicts(formula)
        puts Utils::InfoDisplay.package_summary(
          formula_or_cask:     formula,
          title:               Utils::InfoDisplay::Title.new(
            name:              title_name,
            version:           stable_version,
            installed_version:,
            installed:,
            outdated:,
            warning:           missing_libraries.present?,
            removed:           installed && tap.present? &&
                                 kegs.all? { |keg| keg.tab.tap == tap && keg.deleted_formula? },
            stable:            stable.present?,
            bottled:,
            head:              formula.head.present?,
            keg_only:          formula.keg_only?,
          ),
          shadowed_by:         shadowed_by&.name,
          aliases:             formula.aliases,
          old_names:           formula.oldnames,
          conflicts:,
          installed_conflicts:,
          installation_status:,
          source_url:          github_info(formula),
          tap:,
          license:             formula.license,
          installed_versions:  installed_section_rows(shadowing_formula || formula, verbose:),
          verbose:,
        )

        tab_runtime_deps = kegs.last&.runtime_dependencies
        runtime_deps = if outdated
          formula.runtime_dependencies(read_from_tab: false, undeclared: false).map { { "full_name" => it.name } }
        else
          tab_runtime_deps
        end
        built_from_source = kegs.any? { |keg| !keg.tab.poured_from_bottle }
        installs_from_source = !installed && Utils::InfoDisplay.formula_installs_from_source?(formula)
        dependency_lines = %w[build required recommended optional].filter_map do |type|
          next if type == "build" && !built_from_source && !installs_from_source

          deps = formula.deps.public_send(type).uniq
          next if deps.empty?

          optional_type = ["recommended", "optional"].include?(type)
          tab_deps = tab_runtime_deps if installed && type == "required"
          mark_uninstalled = installed && !optional_type
          dependency_list = decorate_dependencies(deps, tab_runtime_deps: tab_deps, mark_uninstalled:,
                                                  formula_outdated: outdated, missing_library_deps:)
          "#{type.capitalize} (#{deps.count}): #{dependency_list}"
        end
        missing_library_names = missing_libraries.map { |lib| File.basename(lib) }.uniq
        if missing_library_names.present?
          decorated = missing_library_names.map { |lib| pretty_uninstalled(lib, bold: false) }.join(", ")
          dependency_lines << "Missing libraries (#{missing_library_names.count}): #{decorated}"
        end
        if runtime_deps.present?
          installed_count = runtime_deps.count do |dep|
            dep_name = dep["full_name"]&.then { Utils.name_from_full_name(it) }
            next false unless dep_name

            Formula.rack_installed?(dep_name)
          end
          dependency_lines << Utils::InfoDisplay.recursive_runtime_line(
            installed_count, runtime_deps.count, mark_uninstalled: !outdated
          )
        end
        if $stdout.tty? && kegs.any?
          { "Dependents" => false, "Build dependents" => true }.each do |type, build|
            names = self.class.installed_dependent_names(formula.possible_names, build:)
            next if names.empty?

            dependency_lines << if verbose
              "#{type} (#{names.count}): #{names.join(", ")}"
            else
              "#{type}: #{names.count}"
            end
          end
        end
        puts Utils::InfoDisplay.section("Dependencies", dependency_lines) if dependency_lines.present?

        requirements_section = Utils::InfoDisplay.requirements_section(formula.requirements.to_a, bold: true)
        puts requirements_section if requirements_section

        if !formula.options.empty? || formula.head
          ohai "Options"
          Options.dump_for_formula formula
        end

        caveats = Caveats.new(formula, shadowed_path: !verbose)
        if verbose
          binaries_keg = kegs.find(&:linked?) || kegs.last
          binaries = if binaries_keg
            binary_files = [binaries_keg/"bin", binaries_keg/"sbin"].select(&:directory?).flat_map do |dir|
              dir.children.select { |child| child.file? && child.executable? }
            end
            binary_files.map { |path| path.basename.to_s }
          elsif (path_exec_files = formula.bottle&.path_exec_files)
            path_exec_files.map { |path| File.basename(path) }
          end
          if binaries.present?
            binaries = binaries.sort.uniq - caveats.shadowed_path_executables.map(&:first)
            puts Utils::InfoDisplay.binaries_section(binaries, additional_text: caveats.shadowed_path_text)
          end
        end

        if (caveats_string = caveats.to_s.presence)
          ohai "Caveats", caveats_string
        end

        return unless formula.core_formula?

        Utils::Analytics.formula_output(formula, args:)
      end

      sig { params(formula: Formula).returns([T::Array[String], T::Array[String]]) }
      def formula_conflicts(formula)
        installed_conflicts = []
        conflicts = formula.conflicts.filter_map do |conflict|
          resolved = begin
            Formulary.factory(conflict.name)
          rescue FormulaUnavailableError
            nil
          end
          next if resolved && resolved.full_name == formula.full_name

          conflict_name = resolved&.full_name || conflict.name
          reason = " (because #{conflict.reason})" if conflict.reason
          if resolved&.any_version_installed?
            installed_name = Formatter.warning(Formatter.bold(conflict_name))
            installed_conflicts << "#{installed_name}#{reason}"
          end
          "#{conflict_name}#{reason}"
        end
        [installed_conflicts.sort, conflicts.sort]
      end

      private

      sig { void }
      def print_statistics
        return unless HOMEBREW_CELLAR.exist?

        count = Formula.racks.length
        keg_count = Utils.pluralize("keg", count, include_count: true)
        puts "#{keg_count}, #{HOMEBREW_CELLAR.dup.abv}"
      end

      sig { void }
      def print_analytics
        if args.no_named?
          Utils::Analytics.output(args:)
          return
        end

        args.named.to_formulae_and_casks_and_unavailable(method: :resolve_cask).each_with_index do |obj, i|
          puts unless i.zero?

          case obj
          when Formula
            Utils::Analytics.formula_output(obj, args:) if obj.core_formula?
          when Cask::Cask
            Utils::Analytics.cask_output(obj, args:) if obj.tap&.core_cask_tap?
          when FormulaOrCaskUnavailableError
            Utils::Analytics.output(filter: obj.name, args:)
          else
            raise
          end
        end
      end

      sig { params(formula: Formula, user_qualified: T::Boolean).returns([Formula, T.nilable(Tap)]) }
      def display_resolution(formula, user_qualified:)
        return [formula, nil] if user_qualified

        installed_resolution(formula)
      end

      sig { params(formula_or_cask: T.any(Formula, Cask::Cask), quiet: T::Boolean, shadowed_by: T.nilable(Tap)).void }
      def info_formula_or_cask(formula_or_cask, quiet:, shadowed_by: nil)
        case formula_or_cask
        when Formula
          if quiet
            info_formula_summary(formula_or_cask)
          else
            info_formula(formula_or_cask, shadowed_by:)
          end
        when Cask::Cask
          if quiet
            installed_version = formula_or_cask.installed_version
            installed = installed_version.present?
            tab = Cask::Tab.for_cask(formula_or_cask)

            puts oh1_title(info_summary_title(
                             formula_or_cask.full_name,
                             formula_or_cask.desc.presence&.then do |desc|
                               display_names = if formula_or_cask.name.present?
                                 "(#{formula_or_cask.name.join(", ")}) "
                               end
                               "#{display_names}#{desc}"
                             end,
                             installed:,
                           ))
            if installed
              source = T.cast(formula_or_cask.tap, T.nilable(Tap))&.name ||
                       T.cast(tab.source["tap"], T.nilable(String)) ||
                       formula_or_cask.sourcefile_path&.to_s ||
                       T.cast(tab.source["path"], T.nilable(String)) ||
                       github_info(formula_or_cask)
              puts "Cask from #{source}"
              puts Utils::InfoDisplay.installation_summary(installed_version, tab)
            else
              puts "Cask from #{github_info(formula_or_cask)}"
              puts "Not installed"
            end
          else
            info_cask(formula_or_cask)
          end
        end
      end

      sig { params(formula: Formula).returns(T.nilable(Formula)) }
      def shadowing_installed_formula(formula)
        installed_formula, shadowed_by = installed_resolution(formula)
        installed_formula if shadowed_by
      end

      sig { params(formula: Formula, qualified_inputs: T::Set[String]).returns(Formula) }
      def swap_to_installed_formula(formula, qualified_inputs)
        return formula if formula_qualified_by_user?(formula, qualified_inputs)

        installed_resolution(formula).first
      end

      sig { params(version: T.any(T::Boolean, String)).returns(Symbol) }
      def json_version(version)
        version_hash = {
          true => :default,
          "v1" => :v1,
          "v2" => :v2,
        }

        raise UsageError, "invalid JSON version: #{version}" unless version_hash.include?(version)

        version_hash[version]
      end

      sig { params(json: T.any(T::Boolean, String), all_packages: T::Boolean).void }
      def print_json(json, all_packages)
        raise FormulaOrCaskUnspecifiedError if !(all_packages || args.installed?) && args.no_named?

        qualified_inputs = args.named.select { |name| name.include?("/") }.to_set

        json = case json_version(json)
        when :v1, :default
          raise UsageError, "Cannot specify `--cask` when using `--json=v1`!" if args.cask?

          formulae = if all_packages
            Formula.all.sort
          elsif args.installed?
            Formula.installed.sort
          else
            args.named.to_formulae.map { |f| swap_to_installed_formula(f, qualified_inputs) }
          end

          if args.variations?
            formulae.map(&:to_hash_with_variations)
          else
            formulae.map(&:to_hash)
          end
        when :v2
          formulae, casks = if all_packages
            formulae = [] if args.cask?
            formulae ||= Formula.all.sort
            casks = [] if args.formula?
            require "cask/cask"
            casks ||= Cask::Cask.all.sort_by(&:full_name)
            [formulae, casks]
          elsif args.installed?
            formulae = [] if args.cask?
            formulae ||= Formula.installed.sort
            casks = [] if args.formula?
            casks ||= Cask::Caskroom.casks.sort_by(&:full_name)
            [formulae, casks]
          else
            named_formulae, named_casks = T.cast(
              args.named.to_formulae_to_casks(method: :resolve_cask), [T::Array[Formula], T::Array[Cask::Cask]]
            )
            [named_formulae.map { |f| swap_to_installed_formula(f, qualified_inputs) }, named_casks]
          end

          if args.variations?
            {
              "formulae" => formulae.map(&:to_hash_with_variations),
              "casks"    => casks.map(&:to_hash_with_variations),
            }
          else
            {
              "formulae" => formulae.map(&:to_hash),
              "casks"    => casks.map(&:to_h),
            }
          end
        else
          raise
        end

        puts JSON.pretty_generate(json)
      end

      sig { params(name: String, description: T.nilable(String), installed: T::Boolean).returns(String) }
      def info_summary_title(name, description, installed:)
        name = pretty_installed(name) if installed

        description_suffix = description.present? ? ": #{description}" : ""
        "#{name}#{description_suffix}"
      end

      sig { params(formula: Formula, verbose: T::Boolean).returns(T::Array[Utils::InfoDisplay::InstalledVersion]) }
      def installed_section_rows(formula, verbose: false)
        siblings = formula.versioned_formulae
        parent = if (parent_name = formula.unversioned_formula_name)
          begin
            Formulary.factory(parent_name)
          rescue FormulaUnavailableError
            nil
          end
        end
        related = [formula, parent, *siblings].compact.uniq(&:full_name)
        installed = related.select { |f| f.installed_kegs.any? }
        return [] if installed.empty?

        ordered = installed.sort_by do |other|
          newest_keg = other.installed_kegs.max_by(&:scheme_and_version)
          newest_keg ? newest_keg.scheme_and_version : other.pkg_version
        end.reverse
        with_kegs = ordered.flat_map do |other|
          heads, versioned = other.installed_kegs.partition { |keg| keg.version.head? }
          ordered_kegs = [
            *heads.sort_by { |keg| -keg.tab.time.to_i },
            *versioned.sort_by(&:scheme_and_version).reverse,
          ]
          ordered_kegs.each_with_index.map { |keg, index| [other, keg, index.zero?] }
        end
        with_kegs = with_kegs.select { |_other, keg, newest| newest || keg.linked? } unless verbose
        with_kegs.map do |other, keg, newest|
          outdated = other.outdated?
          name_status = pretty_install_status(other.full_name, installed: true, outdated:)
          version = keg.version.to_s
          latest = other.pkg_version.to_s
          version = "#{version} → #{latest}" if newest && outdated && latest != version
          tab_string = keg.tab.to_s
          details = ["Cellar: #{keg}"]
          details << tab_string unless tab_string.empty?
          Utils::InfoDisplay::InstalledVersion.new(
            name:    name_status,
            version:,
            size:    "(#{keg.abv})",
            linked:  keg.linked?,
            details:,
          )
        end
      end

      sig {
        params(dependencies:         T::Array[Dependency],
               tab_runtime_deps:     T.nilable(T::Array[T::Hash[String, T.untyped]]),
               mark_uninstalled:     T::Boolean,
               formula_outdated:     T::Boolean,
               missing_library_deps: T::Set[String]).returns(String)
      }
      def decorate_dependencies(dependencies, tab_runtime_deps: nil, mark_uninstalled: true,
                                formula_outdated: false, missing_library_deps: Set.new)
        dependencies.map do |dep|
          display = dep_display_s(dep)
          matching_tab_dep = tab_runtime_deps&.find do |d|
            name = d["full_name"]
            name == dep.name || name&.then { Utils.name_from_full_name(it) } == dep.name
          end
          full_name = matching_tab_dep&.fetch("full_name") || dep.name
          installed = Formula.rack_installed?(full_name)
          formula = begin
            dep.to_formula
          rescue FormulaUnavailableError, TapFormulaAmbiguityError
            nil
          end
          installed ||= formula.any_version_installed? if !installed && formula
          outdated = installed && formula&.outdated? == true
          warning = missing_library_deps.include?(Utils.name_from_full_name(dep.name))
          needed_by_installed_keg = if formula_outdated && tab_runtime_deps
            matching_tab_dep.present?
          else
            mark_uninstalled
          end
          pretty_install_status(display, warning:, installed:, outdated:,
                                 mark_uninstalled: needed_by_installed_keg, bold: true)
        end.join(", ")
      end

      sig { params(dep: Dependency).returns(String) }
      def dep_display_s(dep)
        return dep.name if dep.option_tags.empty?

        options = dep.option_tags.map { |o| "--#{o}" }.join(" ")
        "#{dep.name} #{options}"
      end

      sig { params(cask: Cask::Cask).void }
      def info_cask(cask)
        require "cask/info"

        Cask::Info.info(cask, args:)
      end

      sig { params(title: String, items: T::Array[NameSize]).void }
      def print_sizes_table(title, items)
        return if items.blank?

        ohai title

        total_size = items.sum(&:size)
        total_size_str = Formatter.disk_usage_readable(total_size)

        name_width = (items.map { |item| item.name.length } + [5]).max
        size_width = (items.map do |item|
          Formatter.disk_usage_readable(item.size).length
        end + [total_size_str.length]).max

        items.each do |item|
          puts format("%-#{name_width}s %#{size_width}s", item.name,
                      Formatter.disk_usage_readable(item.size))
        end

        puts format("%-#{name_width}s %#{size_width}s", "Total", total_size_str)
      end

      sig { params(formulae: T::Array[Formula], casks: T::Array[Cask::Cask]).void }
      def print_sizes(formulae: [], casks: [])
        if formulae.blank? &&
           (args.formulae? || (!args.casks? && args.no_named?))
          formulae = Formula.installed
        end

        if casks.blank? &&
           (args.casks? || (!args.formulae? && args.no_named?))
          casks = Cask::Caskroom.casks
        end

        unless args.casks?
          formula_sizes = formulae.map do |formula|
            kegs = formula.installed_kegs
            size = kegs.sum(&:disk_usage)
            NameSize.new(name: formula.full_name, size:)
          end
          formula_sizes.sort_by! { |f| -f.size }
          print_sizes_table("Formulae sizes:", formula_sizes)
        end

        return if casks.blank? || args.formulae?

        cask_sizes = casks.filter_map do |cask|
          installed_version = cask.installed_version
          next unless installed_version.present?

          versioned_staged_path = cask.caskroom_path.join(installed_version)
          next unless versioned_staged_path.exist?

          size = versioned_staged_path.children.sum(&:disk_usage)
          NameSize.new(name: cask.full_name, size:)
        end
        cask_sizes.sort_by! { |c| -c.size }
        print_sizes_table("Casks sizes:", cask_sizes)
      end
    end
  end
end
