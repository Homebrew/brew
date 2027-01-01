# typed: strict
# frozen_string_literal: true

module Homebrew
  module CLI
    class NamedArgs
      private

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

      sig { params(ref: String, type: String, error: StandardError).void }
      def report_package_error(ref, type, error)
        onoe <<~EOS
          Failed to load #{type}: #{ref}
          #{error}
        EOS
        opoo "Treating #{ref} as a cask." if type == "formula"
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

        warn_about_matching_cask(ref, loaded_type)
      end

      sig { params(ref: String, loaded_type: String).void }
      def warn_about_matching_cask(ref, loaded_type)
        begin
          cask = load_cask(ref)
          return unless cask
        rescue Cask::CaskUnreadableError => e
          # Need to rescue before `CaskUnavailableError` (superclass of this)
          # The cask was found, but there's a problem with its implementation
          report_package_error(ref, "cask", e)
        end
        return if Context.current.quiet?
        return if cask&.old_tokens&.include?(ref)

        opoo package_conflicts_message(ref, loaded_type, cask)
      end
    end
  end
end
