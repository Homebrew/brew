# typed: strict
# frozen_string_literal: true

module Homebrew
  module CLI
    class NamedArgs
      LOCAL_PATH_REGEX = %r{^/|[.]|/$}
      TAP_NAME_REGEX = %r{^[^./]+/[^./]+$}
      private_constant :LOCAL_PATH_REGEX, :TAP_NAME_REGEX

      # Keep existing paths and try to convert others to tap, formula or cask paths.
      # If a cask and formula with the same name exist, includes both their paths
      # unless `only` is specified.
      sig { params(only: T.nilable(Symbol), recurse_tap: T::Boolean).returns(T::Array[Pathname]) }
      def to_paths(only: parent.only_formula_or_cask, recurse_tap: false)
        @to_paths ||= T.let({}, T.nilable(T::Hash[T.nilable(Symbol), T::Array[Pathname]]))
        @to_paths[only] ||= with_api_env do
          downcased_unique_named.flat_map do |name|
            path = Pathname(name).expand_path
            next path if only.nil? && name.match?(LOCAL_PATH_REGEX) && path.exist?

            next tap_paths(name, only:, recurse_tap:) if name.match?(TAP_NAME_REGEX)

            next Formulary.path(name) if only == :formula

            require "cask/cask_loader"

            next Cask::CaskLoader.path(name) if only == :cask

            formula_path = Formulary.path(name)
            cask_path = Cask::CaskLoader.path(name)
            paths = []
            if formula_path.exist? || (!Homebrew::EnvConfig.no_install_from_api? && !CoreTap.instance.installed? &&
                                       Homebrew::API.formula_name?(path.basename.to_s))
              paths << formula_path
            end
            append_cask_path(path, cask_path, paths)

            paths.empty? ? path : paths
          end.uniq.freeze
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

      sig { params(path: Pathname, cask_path: Pathname, paths: T::Array[Pathname]).void }
      def append_cask_path(path, cask_path, paths)
        if cask_path.exist? || (CoreCaskTap.instance.use_api? && !CoreCaskTap.instance.installed? &&
                                Homebrew::API.cask_token?(path.basename.to_s))
          paths << cask_path
        end
      end

      sig {
        params(name: String, only: T.nilable(Symbol), recurse_tap: T::Boolean)
          .returns(T.any(Pathname, T::Array[Pathname]))
      }
      def tap_paths(name, only:, recurse_tap:)
        tap = Tap.fetch(name)
        return tap.path unless recurse_tap
        return tap.formula_files if only == :formula
        return tap.cask_files if only == :cask

        tap.path
      end
    end
  end
end
