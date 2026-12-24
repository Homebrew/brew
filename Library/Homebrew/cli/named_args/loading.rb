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
          raise TapFormulaOrCaskUnavailableError.new(Tap.fetch(tap_name), Utils.name_from_full_name(downcased_name))
        end

        raise NoSuchKegError, name if resolve_formula(name)
      end
    end
  end
end
