# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class Info
      private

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

      sig { params(only: T.nilable(Symbol)).returns(T::Array[T.any(Formula, Cask::Cask)]) }
      def named_info_packages(only: args.only_formula_or_cask)
        resolved_info_packages(only:).map do |package, _|
          raise package if package.is_a?(FormulaOrCaskUnavailableError)

          package
        end
      end

      sig { params(json: T.any(T::Boolean, String), all_packages: T::Boolean).void }
      def print_json(json, all_packages)
        raise FormulaOrCaskUnspecifiedError if !(all_packages || args.installed?) && args.no_named?

        json = case json_version(json)
        when :v1, :default
          raise UsageError, "Cannot specify `--cask` when using `--json=v1`!" if args.cask?

          formulae = if all_packages
            Formula.all.sort
          elsif args.installed?
            Formula.installed.sort
          else
            named_info_packages(only: :formula).grep(Formula)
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
            packages = named_info_packages
            [packages.grep(Formula), packages.grep(Cask::Cask)]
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
    end
  end
end
