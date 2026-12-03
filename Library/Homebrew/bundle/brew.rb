# typed: strict
# frozen_string_literal: true

require "json"
require "tsort"
require "utils"
require "utils/topological_hash"
require "utils/output"
require "bundle/package_type"
require "trust"

module Homebrew
  module Bundle
    class Brew < Homebrew::Bundle::PackageType
      extend Utils::Output::Mixin

      class << self
        sig { override.returns(Symbol) }
        def type = :brew

        sig { override.returns(String) }
        def check_label = "Formula"

        sig { override.params(subclass: T.class_of(Homebrew::Bundle::PackageType)).void }
        def inherited(subclass)
          return if subclass.name == "Homebrew::Bundle::Brew::Services"

          super
        end

        sig { override.void }
        def reset!
          require "bundle/brew_services"

          Homebrew::Bundle::Brew::Services.reset!
          @installed_formulae = T.let(nil, T.nilable(T::Array[String]))
          @outdated_formulae = T.let(nil, T.nilable(T::Array[String]))
          @pinned_formulae = T.let(nil, T.nilable(T::Array[String]))
          @formulae = T.let(nil, T.nilable(T::Array[T::Hash[Symbol, T.untyped]]))
          @formulae_by_full_name = T.let(nil, T.nilable(T::Hash[String, T::Hash[Symbol, T.untyped]]))
          @formulae_by_name = T.let(nil, T.nilable(T::Hash[String, T::Hash[Symbol, T.untyped]]))
          @formula_aliases = T.let(nil, T.nilable(T::Hash[String, String]))
          @formula_oldnames = T.let(nil, T.nilable(T::Hash[String, String]))
        end

        sig {
          params(formulae_by_name: T.nilable(T::Hash[String, T::Hash[Symbol, T.untyped]]))
            .returns(T.nilable(T::Hash[String, T::Hash[Symbol, T.untyped]]))
        }
        attr_writer :formulae_by_name

        sig {
          override
            .params(name: String, no_upgrade: T::Boolean, verbose: T::Boolean, options: Homebrew::Bundle::EntryOption)
            .returns(T::Boolean)
        }
        def preinstall!(name, no_upgrade: false, verbose: false, **options)
          new(name, options).preinstall!(no_upgrade:, verbose:)
        end

        sig {
          override.params(name: String, preinstall: T::Boolean, no_upgrade: T::Boolean, verbose: T::Boolean,
                          force: T::Boolean, options: Homebrew::Bundle::EntryOption).returns(T::Boolean)
        }
        def install!(name, preinstall: true, no_upgrade: false, verbose: false, force: false, **options)
          new(name, options).install!(preinstall:, no_upgrade:, verbose:, force:)
        end

        # Override makes `name` a required argument unlike the parent's default-argument signature.
        # rubocop:disable Sorbet/AllowIncompatibleOverride
        sig {
          override(allow_incompatible: true).params(name: String, options: Homebrew::Bundle::EntryOptions).returns(String)
        }
        # rubocop:enable Sorbet/AllowIncompatibleOverride
        def install_verb(name, options = {})
          return "Reinstalling" if formula_tap_changed?(name)
          return "Pinning" if options[:pin] == true && formula_installed?(name) && !formula_pinned?(name)
          return "Installing" unless formula_upgradable?(name)

          "Upgrading"
        end

        sig { params(formula: String, no_upgrade: T::Boolean).returns(T::Boolean) }
        def formula_installed_and_up_to_date?(formula, no_upgrade: false)
          return false if formula_tap_changed?(formula)
          return false unless formula_installed?(formula)
          return true if no_upgrade_with_args?(no_upgrade, formula)

          !formula_upgradable?(formula)
        end

        sig { params(formula: String, options: Homebrew::Bundle::EntryOptions).returns(T.nilable(T::Boolean)) }
        def link_status_to_check(formula, options)
          unless options.key?(:link)
            return case formula_dump_link_status(formula)
            when true
              false
            when false
              true
            end
          end

          expected_link_status?(options[:link], keg_only: installed_formula(formula).keg_only?)
        end

        sig { params(name: String).returns(Formula) }
        def installed_formula(name)
          Formula[name]
        rescue FormulaUnavailableError
          # A formula that was deleted from its tap is loaded from its keg.
          keg = Keg.from_rack(HOMEBREW_CELLAR/Utils.name_from_full_name(name))
          raise if keg.nil? || formula_tap_changed?(name)

          Formulary.from_path(keg/".brew/#{keg.name}.rb")
        end

        sig { params(link: Homebrew::Bundle::EntryOption, keg_only: T::Boolean).returns(T::Boolean) }
        def expected_link_status?(link, keg_only:)
          case link
          when :overwrite, true
            true
          when false
            false
          else
            !keg_only
          end
        end

        sig { params(formula: String).returns(T.nilable(T::Boolean)) }
        def formula_dump_link_status(formula)
          (
            @formulae_by_full_name&.[](formula) ||
            @formulae_by_name&.[](Utils.name_from_full_name(formula))
          )&.fetch(:link?)
        end

        sig { params(no_upgrade: T::Boolean, formula_name: String).returns(T::Boolean) }
        def no_upgrade_with_args?(no_upgrade, formula_name)
          no_upgrade && Bundle.upgrade_formulae.exclude?(formula_name)
        end

        sig { params(formula: String, array: T::Array[String]).returns(T::Boolean) }
        def formula_in_array?(formula, array)
          return true if array.include?(formula)
          return true if array.include?(Utils.name_from_full_name(formula))

          old_name = formula_oldnames[formula]
          old_name ||= formula_oldnames[Utils.name_from_full_name(formula)]
          return true if old_name && array.include?(old_name)

          resolved_full_name = formula_aliases[formula]
          return false unless resolved_full_name
          return true if array.include?(resolved_full_name)
          return true if array.include?(Utils.name_from_full_name(resolved_full_name))

          false
        end

        sig { params(formula: String).returns(T::Boolean) }
        def formula_installed?(formula)
          # Fully qualified tap formulae can be checked by their Cellar rack name
          # without loading the formula from an untrusted tap.
          return installed_formulae.include?(Utils.name_from_full_name(formula)) if Utils.full_name?(formula)

          formula_in_array?(formula, installed_formulae)
        end

        sig { params(formula: String).returns(T::Boolean) }
        def formula_tap_changed?(formula)
          return false unless Utils.full_name?(formula)

          require "formulary"
          return false unless (name_tap_type = Formulary.tap_formula_name_type(formula, warn: false))

          name, tap, = name_tap_type
          return false unless (keg = Keg.from_rack(HOMEBREW_CELLAR/name))

          keg.tab.tap != tap
        end

        sig { params(formula: String).returns(T::Boolean) }
        def formula_upgradable?(formula)
          return false unless formula_installed?(formula)

          # Reading the formula is needed for authoritative outdated state, so
          # report trust problems before the upgrade check tries to load it.
          if Utils.full_name?(formula) && Homebrew::EnvConfig.require_tap_trust?
            require "trust"

            unless Homebrew::Trust.trusted?(:formula, formula)
              opoo "Cannot check whether #{formula} is outdated because its tap is not trusted. " \
                   "Run `brew trust --formula #{formula}` to trust it."
              return true
            end
          end

          # Check local cache first and then authoritative Homebrew source.
          (formula_in_array?(formula, upgradable_formulae) && Formula[formula].outdated?) || false
        end

        sig { returns(T::Array[String]) }
        def installed_formulae
          @installed_formulae ||= Formula.installed_formula_names
        end

        sig { returns(T::Array[String]) }
        def upgradable_formulae
          outdated_formulae - pinned_formulae
        end

        sig { returns(T::Array[String]) }
        def outdated_formulae
          @outdated_formulae ||= formulae.filter_map { |f| f[:name] if f[:outdated?] }
        end

        sig { returns(T::Array[String]) }
        def pinned_formulae
          @pinned_formulae ||= formulae.filter_map { |f| f[:name] if f[:pinned?] }
        end

        sig { params(formula: String).returns(T::Boolean) }
        def formula_pinned?(formula)
          formula_in_array?(formula, pinned_formulae)
        end

        sig { params(name: String).returns(T.nilable(T::Hash[Symbol, T.untyped])) }
        def find_formula(name)
          formula = T.cast(formulae_by_full_name(name), T.nilable(T::Hash[Symbol, T.untyped]))
          formula.presence || formulae_by_name(name)
        end

        sig { returns(T::Array[T::Hash[Symbol, T.untyped]]) }
        def formulae
          return @formulae if @formulae

          formulae_by_full_name
          # formulae_by_full_name sets @formulae as a side effect of calling sort!
          T.cast(@formulae, T::Array[T::Hash[Symbol, T.untyped]])
        end

        # Returns formula names and all declared dependencies, including optional dependencies.
        sig { params(formulae: T::Array[Formula]).returns(T::Array[String]) }
        def formula_names_with_dependencies(formulae)
          formulae.flat_map do |formula|
            formula.recursive_dependencies { nil }.map(&:name).prepend(formula.full_name)
          end.uniq
        end

        # Returns the full `@formulae_by_full_name` map when called without a name,
        # or a single formula's attribute hash when called with a name.
        sig {
          params(name: T.nilable(String)).returns(
            T.nilable(T.any(T::Hash[Symbol, T.untyped], T::Hash[String, T::Hash[Symbol, T.untyped]])),
          )
        }
        def formulae_by_full_name(name = nil)
          return @formulae_by_full_name[name] if name.present? && @formulae_by_full_name&.key?(name)

          require "formula"
          require "formulary"
          Formulary.enable_factory_cache!

          @formulae_by_name ||= {}
          @formulae_by_full_name ||= {}

          if name.nil?
            formulae = Formula.installed.map { add_formula(it) }
            sort!(formulae)
            return @formulae_by_full_name
          end

          formula = Formula[name]
          add_formula(formula)
        rescue FormulaUnavailableError => e
          opoo "'#{name}' formula is unreadable: #{e}"
          {}
        end

        sig { params(name: String).returns(T.nilable(T::Hash[Symbol, T.untyped])) }
        def formulae_by_name(name)
          T.cast(formulae_by_full_name(name), T.nilable(T::Hash[Symbol, T.untyped])) || @formulae_by_name&.[](name)
        end

        sig { override.params(describe: T::Boolean, no_restart: T::Boolean).returns(String) }
        def dump(describe: false, no_restart: false)
          require "bundle/brew_services"

          requested_formula = formulae.select do |f|
            f[:installed_on_request?]
          end
          trusted_formulae = Homebrew::Trust.trusted_entries(:formula)
          requested_formula.map do |f|
            brewline = if describe && f[:desc].present?
              f[:desc].split("\n").map { |s| "# #{s}\n" }.join
            else
              ""
            end
            brewline += "brew \"#{f[:full_name]}\""

            args = f[:args].map { |arg| "\"#{arg}\"" }.sort.join(", ")
            brewline += ", args: [#{args}]" unless f[:args].empty?
            brewline += ", restart_service: :changed" if !no_restart && Services.started?(f[:full_name])
            brewline += ", link: #{f[:link?]}" unless f[:link?].nil?
            brewline += ", pin: true" if f[:pinned?]
            brewline += ", trusted: true" if trusted_formulae.include?(f[:full_name])
            brewline
          end.join("\n")
        end

        sig { override.params(describe: T::Boolean, no_restart: T::Boolean).returns(String) }
        def dump_output(describe: false, no_restart: false)
          dump(describe:, no_restart:)
        end

        sig { returns(T::Hash[String, String]) }
        def formula_aliases
          return @formula_aliases if @formula_aliases

          @formula_aliases = {}
          formulae.each do |f|
            aliases = f[:aliases]
            next if aliases.blank?

            aliases.each do |a|
              @formula_aliases[a] = f[:full_name]
              if (tap_name = Utils.tap_from_full_name(f[:full_name]))
                @formula_aliases["#{tap_name}/#{a}"] = f[:full_name]
              end
            end
          end
          @formula_aliases
        end

        sig { returns(T::Hash[String, String]) }
        def formula_oldnames
          return @formula_oldnames if @formula_oldnames

          @formula_oldnames = {}
          formulae.each do |f|
            oldnames = f[:oldnames]
            next if oldnames.blank?

            oldnames.each do |oldname|
              @formula_oldnames[oldname] = f[:full_name]
              if (tap_name = Utils.tap_from_full_name(f[:full_name]))
                @formula_oldnames["#{tap_name}/#{oldname}"] = f[:full_name]
              end
            end
          end
          @formula_oldnames
        end

        private

        sig { params(formula: Formula).returns(T::Hash[Symbol, T.untyped]) }
        def add_formula(formula)
          hash = formula_to_hash formula

          raise "formulae_by_name is nil" if @formulae_by_name.nil?
          raise "formulae_by_full_name is nil" if @formulae_by_full_name.nil?

          @formulae_by_name[hash[:name]] = hash
          @formulae_by_full_name[hash[:full_name]] = hash

          hash
        end

        sig { params(formula: Formula).returns(T::Hash[Symbol, T.untyped]) }
        def formula_to_hash(formula)
          keg = if formula.linked?
            link = true if formula.keg_only?
            formula.linked_keg
          else
            link = false unless formula.keg_only?
            formula.any_installed_prefix
          end

          if keg
            require "tab"

            tab = Tab.for_keg(keg)
            args = tab.used_options.map(&:name)
            version = begin
              keg.realpath.basename
            rescue
              # silently handle broken symlinks
              nil
            end.to_s
            args << "HEAD" if version.start_with?("HEAD")
            installed_on_request = tab.installed_on_request if tab.installed_on_request_present?
            runtime_dependencies = if (runtime_deps = tab.runtime_dependencies)
              T.cast(runtime_deps, T::Array[T::Hash[String, T.untyped]]).filter_map { |d| d["full_name"] }
            end
          end

          runtime_dependencies ||= formula.runtime_dependencies.map(&:name)
          runtime_dependencies = runtime_dependencies.select do |name|
            name.is_a?(String) && Dependency.new(name).formula_name?
          end

          bottled = if (stable = formula.stable) && stable.bottle_defined?
            bottle_hash = formula.bottle_hash.deep_symbolize_keys
            stable.bottled?
          end

          {
            name:                   formula.name,
            desc:                   formula.desc,
            oldnames:               formula.oldnames,
            full_name:              formula.full_name,
            aliases:                formula.aliases,
            any_version_installed?: formula.any_version_installed?,
            args:                   Array(args).uniq,
            version:,
            installed_on_request?:  installed_on_request != false,
            dependencies:           runtime_dependencies,
            conflicts_with:         formula.conflicts.map(&:name),
            pinned?:                formula.pinned? || false,
            outdated?:              formula.outdated? || false,
            link?:                  link,
            bottle:                 bottle_hash || false,
            bottled:                bottled || false,
            official_tap:           formula.tap&.official? || false,
          }
        end

        sig { params(formulae: T::Array[T::Hash[Symbol, T.untyped]]).void }
        def sort!(formulae)
          # Step 1: Sort by formula full name while putting tap formulae behind core formulae.
          #         So we can have a nicer output.
          formulae = formulae.sort do |a, b|
            if a[:full_name].exclude?("/") && b[:full_name].include?("/")
              -1
            elsif a[:full_name].include?("/") && b[:full_name].exclude?("/")
              1
            else
              a[:full_name] <=> b[:full_name]
            end
          end

          # Step 2: Sort by formula dependency topology.
          topo = Topo.new
          formulae.each do |f|
            topo[f[:name]] = topo[f[:full_name]] = f[:dependencies].filter_map do |dep|
              ff = formulae_by_name(dep)
              next if ff.blank?
              next unless ff[:any_version_installed?]

              ff[:full_name]
            end
          end

          raise "formulae_by_full_name is nil" if @formulae_by_full_name.nil?
          raise "formulae_by_name is nil" if @formulae_by_name.nil?

          # Stale keg-tab dependency data can form a cycle the live graph does not
          # have (Homebrew/homebrew-bundle#1513), so warn and continue rather than
          # aborting the whole bundle.
          sorted = topo.tsort_with_cycles do |cycles|
            cyclic = cycles.flatten
                           .filter_map { |name| @formulae_by_full_name[name] || @formulae_by_name[name] }
                           .uniq { |f| f[:full_name] }
                           .map { |f| f[:full_name] }
            warning = <<~EOS
              Formulae dependency graph sorting found a circular dependency:
                #{cyclic.join(", ")}
              This is usually caused by stale dependency data in installed keg tabs.
              If it persists, run the following commands and try again:
                brew update
                brew uninstall --ignore-dependencies --force #{cyclic.join(" ")}
            EOS
            [true, false].each do |on_request|
              names = cyclic.select do |name|
                @formulae_by_full_name.fetch(name)[:installed_on_request?] == on_request
              end
              next if names.empty?

              dependency_flag = on_request ? "" : " --as-dependency"
              warning += "  brew install#{dependency_flag} #{names.join(" ")}\n"
            end
            opoo warning
          end

          @formulae = sorted.filter_map { |name| @formulae_by_full_name[name] || @formulae_by_name[name] }
                            .uniq { |f| f[:full_name] }
        end
      end

      sig { params(name: String, options: T::Hash[Symbol, T.untyped]).void }
      def initialize(name = "", options = {})
        @conflicts_with = T.let(nil, T.nilable(T::Array[String]))

        super()
        @full_name = name
        @name = T.let(Utils.name_from_full_name(name), String)
        args = options.fetch(:args, []).map { |arg| "--#{arg}" }
        @args = T.let(args, T::Array[String])
        @conflicts_with_arg = T.let(options.fetch(:conflicts_with, []), T::Array[String])
        @restart_service = T.let(options[:restart_service], T.nilable(T.any(Symbol, T::Boolean)))
        @start_service = T.let(options.fetch(:start_service, @restart_service), T.nilable(T.any(Symbol, T::Boolean)))
        @link = T.let(options.fetch(:link, nil), T.nilable(T.any(Symbol, T::Boolean)))
        @postinstall = T.let(options.fetch(:postinstall, nil), T.nilable(String))
        @version_file = T.let(options.fetch(:version_file, nil), T.nilable(String))
        @trusted = T.let(options.fetch(:trusted, false), T::Boolean)
        pin = options[:pin] == true
        @pin = T.let(pin, T::Boolean)
        @changed = T.let(nil, T.nilable(T::Boolean))
      end

      sig { override.params(formula: Object, no_upgrade: T::Boolean).returns(T::Boolean) }
      def installed_and_up_to_date?(formula, no_upgrade: false)
        name = formula_name(formula)
        return false unless self.class.formula_installed_and_up_to_date?(name, no_upgrade:)

        options = formula_options(formula)
        link_status = self.class.link_status_to_check(name, options)
        return true if link_status.nil?

        self.class.installed_formula(name).linked? == link_status
      end

      sig { override.params(name: Object, no_upgrade: T::Boolean).returns(String) }
      def failure_reason(name, no_upgrade:)
        formula = formula_name(name)
        options = formula_options(name)
        return super(formula, no_upgrade:) unless self.class.formula_installed_and_up_to_date?(formula, no_upgrade:)

        link_status = self.class.link_status_to_check(formula, options)
        return super(formula, no_upgrade:) if link_status.nil?

        link_status = link_status ? "linked" : "unlinked"
        "Formula #{formula} needs to be #{link_status}."
      end

      sig {
        override.params(
          entries:             T::Array[Dsl::Entry],
          exit_on_first_error: T::Boolean,
          no_upgrade:          T::Boolean,
          verbose:             T::Boolean,
        ).returns(T::Array[String])
      }
      def find_actionable(entries, exit_on_first_error: false, no_upgrade: false, verbose: false)
        requested = instance_of?(Homebrew::Bundle::Brew) ? checkable_entries(entries) : format_checkable(entries)

        if exit_on_first_error
          exit_early_check(requested, no_upgrade:)
        else
          full_check(requested, no_upgrade:)
        end
      end

      sig { params(no_upgrade: T::Boolean, verbose: T::Boolean).returns(T::Boolean) }
      def preinstall!(no_upgrade: false, verbose: false)
        return true if self.class.formula_tap_changed?(@full_name)

        if installed? && (self.class.no_upgrade_with_args?(no_upgrade, @name) || @pin ||
                          !self.class.formula_upgradable?(@full_name))
          return true if pin_needed?

          puts "Skipping install of #{@name} formula. It is already installed." if verbose
          @changed = nil
          return false
        end

        true
      end

      sig { params(preinstall: T::Boolean, no_upgrade: T::Boolean, verbose: T::Boolean, force: T::Boolean).returns(T::Boolean) }
      def install!(preinstall: true, no_upgrade: false, verbose: false, force: false)
        if preinstall && installed? && self.class.formula_tap_changed?(@full_name) &&
           self.class.formula_pinned?(@full_name)
          self.class.onoe "#{@name} is pinned. Run `brew unpin --formula #{@name}` before changing taps."
          return false
        end

        # An installed pinned entry only needs its pin unless its requested tap changed.
        install_result = if preinstall && (!@pin || !installed? || self.class.formula_tap_changed?(@full_name))
          install_change_state!(no_upgrade:, verbose:, force:)
        else
          true
        end
        result = install_result

        if installed?
          service_result = service_change_state!(verbose:)
          result &&= service_result

          link_result = link_change_state!(verbose:)
          result &&= link_result

          pin_result = pin_change_state!(verbose:)
          result &&= pin_result

          postinstall_result = postinstall_change_state!(verbose:)
          result &&= postinstall_result

          if result && @version_file.present?
            # Use the version from the environment if it hasn't changed.
            # Strip the revision number because it's not part of the non-Homebrew version.
            version = if !changed? && (env_version = Bundle.formula_versions_from_env(@name))
              PkgVersion.parse(env_version).version
            else
              self.class.installed_formula(@full_name).version
            end.to_s
            File.write(@version_file, "#{version}\n")

            puts "Wrote #{@name} version #{version} to #{@version_file}" if verbose
          end
        end

        result
      end

      sig { params(no_upgrade: T::Boolean, verbose: T::Boolean, force: T::Boolean).returns(T::Boolean) }
      def install_change_state!(no_upgrade:, verbose:, force:)
        require "tap"

        # Trust before tapping: installing the tap loads the formula, which
        # triggers the trust check before any later step could grant trust.
        # Only fully-qualified names map to a tap, so unqualified names cannot
        # be meaningfully trusted.
        Homebrew::Trust.trust!(:formula, @full_name) if @trusted && Utils.full_name?(@full_name)

        if (tap_with_name = ::Tap.with_formula_name(@full_name))
          tap, = tap_with_name
          tap.ensure_installed!
        end

        return false unless resolve_conflicts!(verbose:)

        if installed? && self.class.formula_tap_changed?(@full_name)
          reinstall_args = @args.dup
          reinstall_args << "--force" if force
          @changed = Bundle.brew("reinstall", "--formula", @full_name, *reinstall_args, verbose:)
          return false unless @changed

          Tab.clear_cache
          Formula.clear_cache
          self.class.reset!
          true
        elsif installed?
          upgrade_formula!(verbose:, force:)
        else
          install_formula!(verbose:, force:)
        end
      end

      sig { returns(T::Boolean) }
      def start_service?
        @start_service.present?
      end

      sig { returns(T::Boolean) }
      def start_service_needed?
        require "bundle/brew_services"
        start_service? && !Services.started?(@full_name)
      end

      sig { returns(T::Boolean) }
      def restart_service?
        @restart_service.present?
      end

      sig { returns(T::Boolean) }
      def restart_service_needed?
        return false unless restart_service?

        # Restart if `restart_service: :always`, or if the formula was installed or upgraded
        @restart_service.to_s == "always" || changed?
      end

      sig { returns(T::Boolean) }
      def changed?
        @changed.present?
      end

      sig { params(verbose: T::Boolean).returns(T::Boolean) }
      def service_change_state!(verbose:)
        require "bundle/brew_services"

        file = Services.versioned_service_file(@name)&.to_s

        if restart_service_needed?
          puts "Restarting #{@name} service." if verbose
          Services.restart(@full_name, file:, verbose:)
        elsif start_service_needed?
          puts "Starting #{@name} service." if verbose
          Services.start(@full_name, file:, verbose:)
        else
          true
        end
      end

      sig { params(verbose: T::Boolean).returns(T::Boolean) }
      def link_change_state!(verbose: false)
        link_args = []
        link_status = self.class.expected_link_status?(@link, keg_only: keg_only?)
        cmd = if link_status
          link_args << "--force" if !linked? && keg_only?
          link_args << "--overwrite" if @link == :overwrite
          "link" unless linked?
        elsif linked?
          "unlink"
        end

        if cmd.present?
          verb = "#{cmd}ing".capitalize
          with_args = " with #{link_args.join(" ")}" if link_args.present?
          puts "#{verb} #{@name} formula#{with_args}." if verbose
          return Bundle.brew(cmd, *link_args, @name, verbose:)
        end

        true
      end

      sig { params(verbose: T::Boolean).returns(T::Boolean) }
      def postinstall_change_state!(verbose:)
        return true if @postinstall.blank?
        return true unless changed?

        puts "Running postinstall for #{@name}: #{@postinstall}" if verbose
        Kernel.system(@postinstall) || false
      end

      sig { returns(T::Boolean) }
      def pin_needed?
        @pin && !self.class.formula_pinned?(@full_name)
      end

      sig { params(verbose: T::Boolean).returns(T::Boolean) }
      def pin_change_state!(verbose:)
        return true unless pin_needed?

        puts "Pinning #{@name} formula." if verbose
        Bundle.brew("pin", "--formula", @full_name, verbose:)
      end

      private

      sig { params(formula: Object).returns(String) }
      def formula_name(formula)
        return formula.name if formula.is_a?(Dsl::Entry)
        return formula if formula.is_a?(String)

        raise "formula must be a String or Dsl::Entry, got #{formula.class}: #{formula}"
      end

      sig { params(formula: Object).returns(Homebrew::Bundle::EntryOptions) }
      def formula_options(formula)
        return formula.options if formula.is_a?(Dsl::Entry)

        {}
      end

      sig { returns(T::Boolean) }
      def installed?
        self.class.formula_installed?(@name)
      end

      sig { returns(T::Boolean) }
      def linked?
        self.class.installed_formula(@full_name).linked?
      end

      sig { returns(T::Boolean) }
      def keg_only?
        self.class.installed_formula(@full_name).keg_only?
      end

      sig { returns(T::Array[String]) }
      def conflicts_with
        @conflicts_with ||= begin
          conflicts_with = Set.new
          conflicts_with += @conflicts_with_arg

          if (formula = T.cast(self.class.formulae_by_full_name(@full_name),
                               T.nilable(T::Hash[Symbol, T.untyped]))) &&
             (formula_conflicts_with = formula[:conflicts_with])
            conflicts_with += formula_conflicts_with
          end

          conflicts_with.to_a
        end
      end

      sig { params(verbose: T::Boolean).returns(T::Boolean) }
      def resolve_conflicts!(verbose:)
        conflicts_with.each do |conflict|
          next unless self.class.formula_installed?(conflict)

          if verbose
            puts <<~EOS
              Unlinking #{conflict} formula.
              It is currently installed and conflicts with #{@name}.
            EOS
          end
          return false unless Bundle.brew("unlink", conflict, verbose:)

          next unless restart_service?

          require "bundle/brew_services"
          puts "Stopping #{conflict} service (if it is running)." if verbose
          Services.stop(conflict, verbose:)
        end

        true
      end

      sig { params(verbose: T::Boolean, force: T::Boolean).returns(T::Boolean) }
      def install_formula!(verbose:, force:)
        install_args = @args.dup
        install_args << "--force" << "--overwrite" if force
        install_args << "--skip-link" if @link == false
        with_args = " with #{install_args.join(" ")}" if install_args.present?
        puts "Installing #{@name} formula#{with_args}. It is not currently installed." if verbose
        unless Bundle.brew("install", "--formula", @full_name, *install_args, verbose:)
          @changed = nil
          return false
        end

        self.class.installed_formulae << @name
        @changed = true
        true
      end

      sig { params(verbose: T::Boolean, force: T::Boolean).returns(T::Boolean) }
      def upgrade_formula!(verbose:, force:)
        upgrade_args = []
        upgrade_args << "--force" if force
        with_args = " with #{upgrade_args.join(" ")}" if upgrade_args.present?
        puts "Upgrading #{@name} formula#{with_args}. It is installed but not up-to-date." if verbose
        unless Bundle.brew("upgrade", "--formula", @full_name, *upgrade_args, verbose:)
          @changed = nil
          return false
        end

        @changed = true
        true
      end

      class Topo < Hash
        extend T::Generic
        include TSort
        include Utils::CycleTolerantTSort

        K = type_member { { fixed: String } }
        V = type_member { { fixed: T::Array[String] } }
        Elem = type_member(:out) { { fixed: [String, T::Array[String]] } }

        # TSort interface requires a broader block return type than our implementation.
        # rubocop:disable Sorbet/AllowIncompatibleOverride
        sig {
          override(allow_incompatible: true).params(block: T.proc.params(arg0: String).returns(BasicObject)).void
        }
        # rubocop:enable Sorbet/AllowIncompatibleOverride
        def each_key(&block)
          keys.each(&block)
        end
        alias tsort_each_node each_key

        sig { override.params(node: String, block: T.proc.params(arg0: String).void).void }
        def tsort_each_child(node, &block)
          fetch(node, []).sort.each(&block)
        end
      end
    end
  end
end
