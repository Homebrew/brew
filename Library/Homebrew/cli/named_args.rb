# typed: strict
# frozen_string_literal: true

require "cask/caskroom"
require "cli/args"
require "utils"
require "utils/output"

module Homebrew
  module CLI
    # Helper class for loading formulae/casks from named arguments.
    class NamedArgs < Array
      include Utils::Output::Mixin
      extend T::Generic

      Elem = type_member(:out) { { fixed: String } }

      sig { returns(Args) }
      attr_reader :parent

      sig {
        params(
          args:          String,
          parent:        Args,
          override_spec: T.nilable(Symbol),
          force_bottle:  T::Boolean,
          flags:         T::Array[String],
          cask_options:  T::Boolean,
          without_api:   T::Boolean,
        ).void
      }
      def initialize(
        *args,
        parent: Args.new,
        override_spec: nil,
        force_bottle: false,
        flags: [],
        cask_options: false,
        without_api: false
      )
        super(args)

        @override_spec = override_spec
        @force_bottle = force_bottle
        @flags = flags
        @cask_options = cask_options
        @without_api = without_api
        @parent = parent
      end

      sig { returns(T::Array[Cask::Cask]) }
      def to_casks
        @to_casks ||= T.let(
          to_formulae_and_casks(only: :cask).freeze, T.nilable(T::Array[T.any(Formula, Keg, Cask::Cask)])
        )
        T.cast(@to_casks, T::Array[Cask::Cask])
      end

      sig { returns(T::Array[Formula]) }
      def to_formulae
        @to_formulae ||= T.let(
          to_formulae_and_casks(only: :formula).freeze, T.nilable(T::Array[T.any(Formula, Keg, Cask::Cask)])
        )
        T.cast(@to_formulae, T::Array[Formula])
      end

      # Convert named arguments to {Formula} or {Cask} objects.
      # If both a formula and cask with the same name exist, returns
      # the formula and prints a warning unless `only` is specified.
      sig {
        params(
          only:               T.nilable(Symbol),
          ignore_unavailable: T::Boolean,
          method:             T.nilable(Symbol),
          uniq:               T::Boolean,
          warn:               T::Boolean,
        ).returns(T::Array[T.any(Formula, Keg, Cask::Cask)])
      }
      def to_formulae_and_casks(
        only: parent.only_formula_or_cask, ignore_unavailable: false, method: nil, uniq: true, warn: false
      )
        @to_formulae_and_casks ||= T.let(
          {}, T.nilable(T::Hash[T.nilable(Symbol), T::Array[T.any(Formula, Keg, Cask::Cask)]])
        )
        @to_formulae_and_casks[only] ||= downcased_unique_named.flat_map do |name|
          load_formula_or_cask(name, only:, method:, warn:)
        rescue FormulaUnreadableError, FormulaClassUnavailableError,
               TapFormulaUnreadableError, TapFormulaClassUnavailableError,
               Cask::CaskUnreadableError
          # Need to rescue before `*UnavailableError` (superclass of this)
          # The formula/cask was found, but there's a problem with its implementation
          raise
        rescue NoSuchKegError, FormulaUnavailableError, Cask::CaskUnavailableError, FormulaOrCaskUnavailableError
          ignore_unavailable ? [] : raise
        end.freeze

        if uniq
          @to_formulae_and_casks.fetch(only).uniq.freeze
        else
          @to_formulae_and_casks.fetch(only)
        end
      end

      sig {
        params(only: T.nilable(Symbol), method: T.nilable(Symbol))
          .returns([T::Array[T.any(Formula, Keg)], T::Array[Cask::Cask]])
      }
      def to_formulae_to_casks(only: parent.only_formula_or_cask, method: nil)
        @to_formulae_to_casks ||= T.let(
          {}, T.nilable(T::Hash[[T.nilable(Symbol), T.nilable(Symbol)],
                                [T::Array[T.any(Formula, Keg)], T::Array[Cask::Cask]]])
        )
        partitioned = to_formulae_and_casks(only:, method:).partition { |o| o.is_a?(Formula) || o.is_a?(Keg) }
                                                           .map(&:freeze)
                                                           .freeze
        @to_formulae_to_casks[[method, only]] =
          T.cast(partitioned, [T::Array[T.any(Formula, Keg)], T::Array[Cask::Cask]])
      end

      # Returns formulae and casks after validating that a tap is present for each of them.
      sig { returns(T::Array[T.any(Formula, Keg, Cask::Cask)]) }
      def to_formulae_and_casks_with_taps
        formulae_and_casks_with_taps, formulae_and_casks_without_taps =
          to_formulae_and_casks.partition do |formula_or_cask|
            T.cast(formula_or_cask, T.any(Formula, Cask::Cask)).tap&.installed?
          end

        return formulae_and_casks_with_taps if formulae_and_casks_without_taps.empty?

        types = []
        types << "formulae" if formulae_and_casks_without_taps.any?(Formula)
        types << "casks" if formulae_and_casks_without_taps.any?(Cask::Cask)

        package_names = formulae_and_casks_without_taps.sort_by(&:to_s).join("\n  ")
        odie <<~ERROR
          These #{types.join(" and ")} are not in any locally installed taps.

            #{package_names}

          You may need to run `brew tap` to install additional taps.
        ERROR
      end

      sig {
        params(only: T.nilable(Symbol), method: T.nilable(Symbol), uniq: T::Boolean)
          .returns(T::Array[T.any(Formula, Keg, Cask::Cask, T::Array[Keg],
                                  FormulaOrCaskUnavailableError, NoSuchKegError)])
      }
      def to_formulae_and_casks_and_unavailable(only: parent.only_formula_or_cask, method: nil, uniq: true)
        @to_formulae_casks_unknowns ||= T.let(
          {},
          T.nilable(T::Hash[
            [T.nilable(Symbol), T::Boolean],
            T::Array[T.any(Formula, Keg, Cask::Cask, T::Array[Keg],
                           FormulaOrCaskUnavailableError, NoSuchKegError)],
          ]),
        )
        items = downcased_unique_named.map do |name|
          load_formula_or_cask(name, only:, method:)
        rescue FormulaOrCaskUnavailableError, NoSuchKegError => e
          e
        end
        items = items.uniq if uniq
        @to_formulae_casks_unknowns[[method, uniq]] = items.freeze
      end

      sig { params(uniq: T::Boolean).returns(T::Array[Formula]) }
      def to_resolved_formulae(uniq: true)
        unless @to_resolved_formulae
          formulae = to_formulae_and_casks(only: :formula, method: :resolve, uniq:).freeze
          @to_resolved_formulae = T.let(formulae, T.nilable(T::Array[T.any(Formula, Keg, Cask::Cask)]))
        end
        T.cast(@to_resolved_formulae, T::Array[Formula])
      end

      sig { returns(T::Array[Cask::Cask]) }
      def to_resolved_casks
        T.cast(to_formulae_and_casks(only: :cask, method: :resolve), T::Array[Cask::Cask])
      end

      sig { params(only: T.nilable(Symbol)).returns([T::Array[Formula], T::Array[Cask::Cask]]) }
      def to_resolved_formulae_to_casks(only: parent.only_formula_or_cask)
        T.cast(to_formulae_to_casks(only:, method: :resolve), [T::Array[Formula], T::Array[Cask::Cask]])
      end

      LOCAL_PATH_REGEX = %r{^/|[.]|/$}
      TAP_NAME_REGEX = %r{^[^./]+/[^./]+$}
      private_constant :LOCAL_PATH_REGEX, :TAP_NAME_REGEX

      # Keep existing paths and try to convert others to tap, formula or cask paths.
      # If a cask and formula with the same name exist, includes both their paths
      # unless `only` is specified.
      sig { params(only: T.nilable(Symbol), recurse_tap: T::Boolean).returns(T::Array[Pathname]) }
      def to_paths(only: parent.only_formula_or_cask, recurse_tap: false)
        require "api/env"

        @to_paths ||= T.let({}, T.nilable(T::Hash[T.nilable(Symbol), T::Array[Pathname]]))
        @to_paths[only] ||= Homebrew::API.with_no_api_env_if_needed(@without_api) do
          downcased_unique_named.flat_map do |name|
            path = Pathname(name).expand_path
            if only.nil? && name.match?(LOCAL_PATH_REGEX) && path.exist?
              path
            elsif name.match?(TAP_NAME_REGEX)
              tap = Tap.fetch(name)

              if recurse_tap
                next tap.formula_files if only == :formula
                next tap.cask_files if only == :cask
              end

              tap.path
            else
              next Formulary.path(name) if only == :formula

              require "cask/cask_loader"

              next Cask::CaskLoader.path(name) if only == :cask

              formula_path = Formulary.path(name)
              cask_path = Cask::CaskLoader.path(name)

              paths = []

              if formula_path.exist? ||
                 (!Homebrew::EnvConfig.no_install_from_api? &&
                 !CoreTap.instance.installed? &&
                 Homebrew::API.formula_name?(path.basename.to_s))
                paths << formula_path
              end
              if cask_path.exist? ||
                 (CoreCaskTap.instance.use_api? &&
                 !CoreCaskTap.instance.installed? &&
                 Homebrew::API.cask_token?(path.basename.to_s))
                paths << cask_path
              end

              paths.empty? ? path : paths
            end
          end.uniq.freeze
        end
      end

      sig { returns(T::Array[Keg]) }
      def to_default_kegs
        @to_default_kegs ||= T.let(formula_kegs(:default_kegs), T.nilable(T::Array[Keg]))
      end

      sig { returns(T::Array[Keg]) }
      def to_latest_kegs
        @to_latest_kegs ||= T.let(formula_kegs(:latest_kegs), T.nilable(T::Array[Keg]))
      end

      sig { returns(T::Array[Keg]) }
      def to_kegs
        @to_kegs ||= T.let(formula_kegs(:kegs), T.nilable(T::Array[Keg]))
      end

      sig {
        params(only: T.nilable(Symbol), ignore_unavailable: T::Boolean, method: Symbol)
          .returns([T::Array[Keg], T::Array[Cask::Cask]])
      }
      def to_kegs_to_casks(only: parent.only_formula_or_cask, ignore_unavailable: false, method: :default_kegs)
        key = [method, only, ignore_unavailable]

        @to_kegs_to_casks ||= T.let(
          {},
          T.nilable(
            T::Hash[
              [T.nilable(Symbol), T.nilable(Symbol), T::Boolean],
              [T::Array[Keg], T::Array[Cask::Cask]],
            ],
          ),
        )
        @to_kegs_to_casks[key] ||= begin
          partitioned = to_formulae_and_casks(only:, ignore_unavailable:, method:)
                        .partition { |o| o.is_a?(Keg) }
                        .map(&:freeze)
                        .freeze
          T.cast(partitioned, [T::Array[Keg], T::Array[Cask::Cask]])
        end
      end

      sig { returns(T::Array[Tap]) }
      def to_taps
        return @to_taps if @to_taps

        to_taps = downcased_unique_named.map { |name| Tap.fetch name }.uniq.freeze
        @to_taps = T.let(to_taps, T.nilable(T::Array[Tap]))
        to_taps
      end

      sig { returns(T::Array[Tap]) }
      def to_installed_taps
        return @to_installed_taps if @to_installed_taps

        to_installed_taps = to_taps.each do |tap|
          raise TapUnavailableError, tap.name unless tap.installed?
        end.uniq.freeze
        @to_installed_taps = T.let(to_installed_taps, T.nilable(T::Array[Tap]))
        to_installed_taps
      end

      sig { returns(T::Array[String]) }
      def homebrew_tap_cask_names
        downcased_unique_named.grep(HOMEBREW_CASK_TAP_CASK_REGEX)
      end

      sig { returns(T::Array[String]) }
      def downcased_unique_named
        # Only lowercase names, not paths, bottle filenames or URLs
        map do |arg|
          if arg.include?("/") || arg.end_with?(".tar.gz") || File.exist?(arg)
            arg
          else
            arg.downcase
          end
        end.uniq
      end

      private

      sig { params(method: Symbol).returns(T::Array[Keg]) }
      def formula_kegs(method)
        require "missing_formula"

        kegs = to_formulae_and_casks(only: :formula, method:).freeze
        T.cast(kegs, T::Array[Keg])
      rescue NoSuchKegError => e
        if (reason = MissingFormula.suggest_command(e.name, "uninstall"))
          $stderr.puts reason
        end
        raise
      end

      sig {
        params(name: String, only: T.nilable(Symbol), method: T.nilable(Symbol), warn: T::Boolean)
          .returns(T.any(Formula, Keg, Cask::Cask, T::Array[Keg]))
      }
      def load_formula_or_cask(name, only: nil, method: nil, warn: false)
        require "api/env"

        Homebrew::API.with_no_api_env_if_needed(@without_api) do
          if method == :bottle && only != :cask && HOMEBREW_BOTTLES_EXTNAME_REGEX.match?(name)
            return Formulary.from_bottle(name, @override_spec || :stable, force_bottle: @force_bottle, flags: @flags)
          end

          formula_or_kegs = if only != :cask
            begin
              case method
              when nil, :factory, :bottle, :resolve_cask
                Formulary.factory(name, @override_spec || :stable, warn:, force_bottle: @force_bottle, flags: @flags)
              when :resolve then resolve_formula(name)
              when :latest_kegs then resolve_latest_keg(name)
              when :default_kegs then resolve_default_keg(name)
              when :kegs then resolve_kegs(name)[1]
              else
                raise
              end
            rescue FormulaUnreadableError, FormulaClassUnavailableError,
                   TapFormulaUnreadableError, TapFormulaClassUnavailableError,
                   FormulaSpecificationError => e
              # Need to rescue before `FormulaUnavailableError` (superclass of this)
              # The formula was found, but there's a problem with its implementation
              unreadable_error = e
              nil
            rescue NoSuchKegError, FormulaUnavailableError => e
              raise e if only == :formula
            end
          end

          if only == :formula
            return formula_or_kegs if formula_or_kegs
          elsif formula_or_kegs && (!formula_or_kegs.is_a?(Formula) || formula_or_kegs.tap&.core_tap?)
            warn_if_cask_conflicts(name, "formula")
            return formula_or_kegs
          else
            require "cask/cask_loader"

            return formula_or_kegs if formula_or_kegs && prefer_formula_to_tapped_cask?(name)

            want_keg_like_cask = [:latest_kegs, :default_kegs, :kegs].include?(method)

            cask = begin
              config = Cask::Config.from_args(@parent) if @cask_options
              untrusted_installed_cask = (load_untrusted_installed_cask(name, config:) if want_keg_like_cask)
              candidate_cask = untrusted_installed_cask
              candidate_cask ||= if want_keg_like_cask || method == :resolve
                Cask::CaskLoader.load_prefer_installed(name, config:, warn:)
              else
                Cask::CaskLoader.load(name, config:, warn:, fallback_to_installed: method == :resolve_cask)
              end
              if unreadable_error
                onoe <<~EOS
                  Failed to load formula: #{name}
                  #{unreadable_error}
                EOS
                opoo "Treating #{name} as a cask."
              end

              # If we're trying to get a keg-like Cask, do our best to use the same cask
              # file that was used for installation, if possible.
              if want_keg_like_cask && !untrusted_installed_cask && (candidate_tap = candidate_cask.tap) &&
                 (candidate_cask.installed? || candidate_cask.installed_name_from_other_tap)
                # Another tap's cask can be installed under this cask's new or old token.
                installed_caskfile = [candidate_cask.token, *candidate_cask.old_tokens]
                                     .filter_map { |token| Cask::Caskroom.cask_installed_caskfile(token) }
                                     .find { |path| !candidate_cask.installed_name_from_other_tap(path) }
                raise Cask::TapCaskUnavailableError.new(candidate_tap, candidate_cask.token) unless installed_caskfile

                candidate_cask = Cask::CaskLoader.load_from_installed_caskfile(installed_caskfile)

                requested_tap, requested_token = Tap.with_cask_token(name)
                if requested_tap && requested_token &&
                   (installed_cask_tap = candidate_cask.tab.tap) && installed_cask_tap != requested_tap
                  raise Cask::TapCaskUnavailableError.new(requested_tap, requested_token)
                end
              end

              candidate_cask
            rescue Homebrew::UntrustedTapError
              raise unless want_keg_like_cask

              load_untrusted_installed_cask(name, config:) || raise
            rescue Cask::CaskUnreadableError, Cask::CaskInvalidError, JSON::ParserError => e
              # If we're trying to get a keg-like Cask, do our best to handle it
              # not being readable and return something that can be used.
              if want_keg_like_cask
                installed_cask_placeholder(name, config:, installed_caskfile:)
              else
                # Need to rescue before `CaskUnavailableError` (superclass of this)
                # The cask was found, but there's a problem with its implementation
                unreadable_error ||= e
                nil
              end
            rescue Cask::CaskUnavailableError => e
              raise e if only == :cask
            end

            # Prioritise formulae unless it's a core tap cask (we already prioritised core tap formulae above)
            if formula_or_kegs && !cask&.tap&.core_cask_tap?
              if cask || unreadable_error
                onoe <<~EOS if unreadable_error
                  Failed to load cask: #{name}
                  #{unreadable_error}
                EOS
                opoo package_conflicts_message(name, "formula", cask) unless Context.current.quiet?
              end
              return formula_or_kegs
            elsif cask
              if want_keg_like_cask && only.nil? && cask.old_tokens.include?(name) && !cask.installed? &&
                 !Formulary.loader_for(name, warn: false).is_a?(Formulary::NullLoader)
                raise NoSuchKegError, name
              elsif formula_or_kegs && !Context.current.quiet?
                opoo package_conflicts_message(name, "cask", formula_or_kegs)
              end

              return cask
            end
          end

          raise unreadable_error if unreadable_error

          downcased_name = name.downcase
          if (tap_name = Utils.tap_from_full_name(downcased_name))
            raise TapFormulaOrCaskUnavailableError.new(Tap.fetch(tap_name),
                                                       Utils.name_from_full_name(downcased_name))
          end

          raise NoSuchKegError, name if resolve_formula(name)
        end
      end

      sig {
        params(name: String, config: T.nilable(Cask::Config))
          .returns(T.nilable(Cask::Cask))
      }
      def load_untrusted_installed_cask(name, config: nil)
        return unless Homebrew::EnvConfig.require_tap_trust?

        require "trust"

        requested_tap, token = Tap.with_cask_token(name) || [nil, name]
        token = ::Utils.name_from_full_name(token)
        installed_cask = Cask::Cask.new(token, config:)
        installed_caskfile = installed_cask.installed_caskfile
        return unless installed_caskfile&.exist?

        installed_tap = installed_cask.tab.tap
        return unless installed_tap
        return if requested_tap && requested_tap != installed_tap
        return if Homebrew::Trust.trusted?(:cask, "#{installed_tap.name}/#{token}")

        if installed_caskfile.extname == ".json"
          return Cask::CaskLoader.load_from_installed_caskfile(installed_caskfile, config:, api_fallback: false)
        end

        installed_cask_placeholder(name, config:)
      end

      sig {
        params(name: String, config: T.nilable(Cask::Config), installed_caskfile: T.nilable(Pathname))
          .returns(Cask::Cask)
      }
      def installed_cask_placeholder(name, config:, installed_caskfile: nil)
        requested_tap, token = Tap.with_cask_token(name) || [nil, name]
        # A renamed cask can be installed under another token.
        installed_token = installed_caskfile ? Cask::CaskLoader.token_from_path(installed_caskfile) : token
        installed_tap = Cask::Cask.new(installed_token).tab.tap
        if requested_tap && installed_tap && installed_tap != requested_tap
          raise Cask::TapCaskUnavailableError.new(requested_tap, token)
        end

        cask_version = Cask::Caskroom.cask_installed_version(installed_token)
        Cask::Cask.new(installed_token, tap: installed_tap || requested_tap, config:) do
          version cask_version if cask_version
        end
      end

      sig { params(name: String).returns(Formula) }
      def resolve_formula(name)
        Formulary.resolve(name, spec: @override_spec, force_bottle: @force_bottle, flags: @flags)
      end

      sig { params(name: String).returns([Pathname, T::Array[Keg]]) }
      def resolve_kegs(name)
        raise UsageError if name.blank?

        require "keg"

        rack = Formulary.to_rack(name.downcase)

        kegs = if rack.directory?
          rack.subdirs.map { |d| Keg.new(d) }
        else
          []
        end

        requested_tap, requested_formula = Tap.with_formula_name(name)
        if requested_tap && requested_formula
          kegs = kegs.select do |keg|
            keg.tab.tap == requested_tap
          end

          raise NoSuchKegError.new(requested_formula, tap: requested_tap) if kegs.none?
        end

        raise NoSuchKegError, name if kegs.none?

        [rack, kegs]
      end

      sig { params(name: String).returns(Keg) }
      def resolve_latest_keg(name)
        _, kegs = resolve_kegs(name)

        # Return keg if it is the only installed keg
        return kegs.fetch(0) if kegs.length == 1

        stable_kegs = kegs.reject { |keg| keg.version.head? }

        latest_keg = if stable_kegs.empty?
          kegs.max_by do |keg|
            [keg.tab.source_modified_time, keg.version.revision]
          end
        else
          stable_kegs.max_by(&:scheme_and_version)
        end
        raise NoSuchKegError, name if latest_keg.nil?

        latest_keg
      end

      sig { params(name: String).returns(Keg) }
      def resolve_default_keg(name)
        rack, kegs = resolve_kegs(name)
        return kegs.fetch(0) if kegs.length == 1

        preferred = kegs.find(&:optlinked?) || kegs.find(&:linked?)
        return preferred if preferred

        begin
          f = if name.include?("/") || File.exist?(name)
            Formulary.factory(name)
          else
            Formulary.from_rack(rack)
          end

          prefix = f.latest_installed_prefix.to_s
          latest = kegs.find { |keg| keg.to_path == prefix }
          return latest if latest
        rescue FormulaUnavailableError
          # The installed versions can still be listed and removed without a formula.
        end

        versions = kegs.map(&:version).sort.join(", ")
        raise MultipleVersionsInstalledError, <<~EOS
          #{rack.basename} has multiple installed versions: #{versions}
          Run `brew uninstall --force #{name}` to remove all versions.
        EOS
      end

      sig {
        params(
          ref: String, loaded_type: String,
          package: T.nilable(T.any(T::Array[T.any(Formula, Keg)], Cask::Cask, Formula, Keg, String))
        ).returns(String)
      }
      def package_conflicts_message(ref, loaded_type, package)
        message = "Treating #{ref} as a #{loaded_type}."
        case package
        when Formula, Keg, Array
          message += " For the formula, "
          if package.is_a?(Formula) && package.tap
            message += "use #{Utils.fully_qualified_name(package)} or "
          end
          message += "specify the `--formula` flag. To silence this message, use the `--cask` flag."
        when Cask::Cask, String
          message += " For the cask, "
          package = Utils.fully_qualified_name(package) if package.is_a?(Cask::Cask) && package.tap
          message += "use #{package} or " if package.is_a?(String) && package != ref
          message += "specify the `--cask` flag. To silence this message, use the `--formula` flag."
        end
        message.freeze
      end

      sig { params(ref: String).returns(T::Boolean) }
      def prefer_formula_to_tapped_cask?(ref)
        return false unless Tap.with_cask_token(ref)

        require "cask/cask_loader"

        loader = Cask::CaskLoader.loader_for(ref, warn: false)
        return false unless loader.is_a?(Cask::CaskLoader::FromTapLoader)
        return false if loader.tap.core_cask_tap? && loader.tap.implicitly_trusted?

        if !Context.current.quiet? && loader.path.file?
          opoo package_conflicts_message(ref, "formula", "#{loader.tap}/#{loader.token}")
        end
        true
      end

      sig { params(ref: String, loaded_type: String).void }
      def warn_if_cask_conflicts(ref, loaded_type)
        return if prefer_formula_to_tapped_cask?(ref)

        unless defined?(Cask::CaskLoader)
          api_cask = CoreCaskTap.instance.use_api? &&
                     (Homebrew::API.cask_token?(ref) || Homebrew::API.cask_renames.key?(ref) ||
                      Homebrew::API.cask_tap_migrations.key?(ref))
          tapped_cask = Tap.any? do |tap|
            tap.cask_tokens.include?(ref) || tap.cask_renames.key?(ref) || tap.tap_migrations.key?(ref)
          end
          installed_cask = Cask::Caskroom.cask_installed?(ref)
          return if !api_cask && !tapped_cask && !installed_cask

          require "cask/cask_loader"
        end

        available = true
        cask = begin
          Cask::CaskLoader.load(ref, warn: false)
        rescue Cask::CaskUnreadableError => e
          # Need to rescue before `CaskUnavailableError` (superclass of this)
          # The cask was found, but there's a problem with its implementation
          onoe <<~EOS
            Failed to load cask: #{ref}
            #{e}
          EOS
          nil
        rescue Cask::CaskUnavailableError
          # No ref conflict with a cask, do nothing
          available = false
          nil
        end
        return unless available
        return if Context.current.quiet?
        return if cask&.old_tokens&.include?(ref)

        opoo package_conflicts_message(ref, loaded_type, cask)
      end
    end
  end
end
