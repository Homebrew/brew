# typed: strict
# frozen_string_literal: true

module Homebrew
  module CLI
    class NamedArgs
      private

      sig {
        params(name: String, only: T.nilable(Symbol), method: T.nilable(Symbol), warn: T::Boolean)
          .returns(T.any(Formula, Keg, Cask::Cask, T::Array[Keg]))
      }
      def load_formula_or_cask(name, only: nil, method: nil, warn: false)
        if bottle_argument?(name, method, only)
          return Formulary.from_bottle(name, @override_spec || :stable, force_bottle: @force_bottle, flags: @flags)
        end

        formula_or_kegs, unreadable_error = load_formula_or_kegs(name, method:, only:, warn:)

        if only == :formula
          return formula_or_kegs if formula_or_kegs
        elsif formula_or_kegs && prioritise_formula?(formula_or_kegs)
          warn_if_cask_conflicts(name, "formula")
          return formula_or_kegs
        else
          require "cask/cask_loader"

          return formula_or_kegs if formula_or_kegs && prefer_formula_to_tapped_cask?(name)

          keg_like = [:latest_kegs, :default_kegs, :kegs].include?(method)

          cask = begin
            config = Cask::Config.from_args(@parent) if @cask_options
            load_cask(name, config:, method:, warn:, keg_like:, formula_error: unreadable_error,
                      required: only == :cask)
          rescue Cask::CaskUnreadableError, Cask::CaskInvalidError, JSON::ParserError => e
            # The cask was found, but there's a problem with its implementation
            unreadable_error ||= e
            nil
          end

          package = preferred_package(name, formula_or_kegs, cask, unreadable_error, keg_like:, only:)
          return package if package
        end

        raise unreadable_error if unreadable_error

        raise_package_unavailable(name)
      end

      sig { params(formula_or_kegs: T.any(Formula, Keg, T::Array[Keg])).returns(T::Boolean) }
      def prioritise_formula?(formula_or_kegs)
        !formula_or_kegs.is_a?(Formula) || formula_or_kegs.tap&.core_tap? == true
      end

      sig { params(name: String).returns(T.noreturn) }
      def raise_package_unavailable(name)
        downcased_name = name.downcase
        if (tap_name = Utils.tap_from_full_name(downcased_name))
          raise TapFormulaOrCaskUnavailableError.new(Tap.fetch(tap_name), Utils.name_from_full_name(downcased_name))
        end

        raise NoSuchKegError, name if resolve_formula(name)
      end

      sig { params(name: String, method: T.nilable(Symbol), only: T.nilable(Symbol)).returns(T::Boolean) }
      def bottle_argument?(name, method, only)
        method == :bottle && only != :cask && HOMEBREW_BOTTLES_EXTNAME_REGEX.match?(name)
      end

      sig {
        params(name: String, method: T.nilable(Symbol), only: T.nilable(Symbol), warn: T::Boolean)
          .returns([T.nilable(T.any(Formula, Keg, T::Array[Keg])), T.nilable(StandardError)])
      }
      def load_formula_or_kegs(name, method:, only:, warn:)
        return [nil, nil] if only == :cask

        package = case method
        when nil, :factory, :bottle, :resolve_cask
          Formulary.factory(name, @override_spec || :stable, warn:, force_bottle: @force_bottle, flags: @flags)
        when :resolve then resolve_formula(name)
        when :latest_kegs then resolve_latest_keg(name)
        when :default_kegs then resolve_default_keg(name)
        when :kegs then resolve_kegs(name)[1]
        else
          raise
        end
        [package, nil]
      rescue FormulaUnreadableError, FormulaClassUnavailableError,
             TapFormulaUnreadableError, TapFormulaClassUnavailableError,
             FormulaSpecificationError => e
        # Need to rescue before `FormulaUnavailableError` (superclass of this)
        # The formula was found, but there's a problem with its implementation
        [nil, e]
      rescue NoSuchKegError, FormulaUnavailableError => e
        raise e if only == :formula

        [nil, nil]
      end

      sig {
        params(name: String, formula_or_kegs: T.nilable(T.any(Formula, Keg, T::Array[Keg])),
               cask: T.nilable(Cask::Cask), unreadable_error: T.nilable(StandardError), keg_like: T::Boolean,
               only: T.nilable(Symbol))
          .returns(T.nilable(T.any(Formula, Keg, Cask::Cask, T::Array[Keg])))
      }
      def preferred_package(name, formula_or_kegs, cask, unreadable_error, keg_like:, only:)
        # Prioritise formulae unless it's a core tap cask (we already prioritised core tap formulae above)
        if formula_or_kegs && !cask&.tap&.core_cask_tap?
          report_conflicting_cask(name, cask, unreadable_error)
          return formula_or_kegs
        end
        return unless cask

        if keg_like && only.nil? && cask.old_tokens.include?(name) && !cask.installed? &&
           !Formulary.loader_for(name, warn: false).is_a?(Formulary::NullLoader)
          raise NoSuchKegError, name
        elsif formula_or_kegs && !Context.current.quiet?
          opoo package_conflicts_message(name, "cask", formula_or_kegs)
        end

        cask
      end

      sig { params(name: String, cask: T.nilable(Cask::Cask), unreadable_error: T.nilable(StandardError)).void }
      def report_conflicting_cask(name, cask, unreadable_error)
        return if !cask && !unreadable_error

        report_package_error(name, "cask", unreadable_error) if unreadable_error
        opoo package_conflicts_message(name, "formula", cask) unless Context.current.quiet?
      end

      sig {
        params(name: String, config: T.nilable(Cask::Config), method: T.nilable(Symbol), warn: T::Boolean,
               keg_like: T::Boolean, formula_error: T.nilable(StandardError), required: T::Boolean)
          .returns(T.nilable(Cask::Cask))
      }
      def load_cask(name, config: nil, method: nil, warn: false, keg_like: false, formula_error: nil, required: false)
        untrusted_cask = load_untrusted_installed_cask(name, config:) if keg_like
        cask = untrusted_cask
        cask ||= load_requested_cask(name, config:, method:, warn:, keg_like:)
        report_package_error(name, "formula", formula_error) if formula_error

        # If we're trying to get a keg-like Cask, do our best to use the same cask
        # file that was used for installation, if possible.
        if keg_like && !untrusted_cask && (candidate_tap = cask.tap) &&
           (cask.installed? || cask.installed_name_from_other_tap)
          installed_caskfile = installed_caskfile_for_tap(cask, candidate_tap)

          cask = Cask::CaskLoader.load_from_installed_caskfile(installed_caskfile)
          requested = Tap.with_cask_token(name)
          check_cask_tap(*requested, cask.tab.tap) if requested
        end

        cask
      rescue Homebrew::UntrustedTapError
        raise unless keg_like

        load_untrusted_installed_cask(name, config:) || raise
      rescue Cask::CaskUnreadableError, Cask::CaskInvalidError, JSON::ParserError
        # Need to rescue before `CaskUnavailableError` (superclass of this)
        # A keg-like cask can use the installed metadata even when the cask is unreadable.
        raise unless keg_like

        installed_cask_placeholder(name, config:, installed_caskfile:)
      rescue Cask::CaskUnavailableError
        raise if required
      end

      sig {
        params(name: String, config: T.nilable(Cask::Config), method: T.nilable(Symbol), warn: T::Boolean,
               keg_like: T::Boolean)
          .returns(Cask::Cask)
      }
      def load_requested_cask(name, config:, method:, warn:, keg_like:)
        if keg_like || method == :resolve
          Cask::CaskLoader.load_prefer_installed(name, config:, warn:)
        else
          Cask::CaskLoader.load(name, config:, warn:, fallback_to_installed: method == :resolve_cask)
        end
      end

      sig { params(cask: Cask::Cask, candidate_tap: Tap).returns(Pathname) }
      def installed_caskfile_for_tap(cask, candidate_tap)
        # Another tap's cask can be installed under this cask's new or old token.
        installed_caskfile = [cask.token, *cask.old_tokens]
                             .filter_map { |token| Cask::Caskroom.cask_installed_caskfile(token) }
                             .find { |path| !cask.installed_name_from_other_tap(path) }
        raise Cask::TapCaskUnavailableError.new(candidate_tap, cask.token) unless installed_caskfile

        installed_caskfile
      end
    end
  end
end
