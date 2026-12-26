# typed: strict
# frozen_string_literal: true

module Homebrew
  module CLI
    class NamedArgs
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

      private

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
    end
  end
end
