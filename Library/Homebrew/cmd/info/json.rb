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

        v2 = json_version(json) == :v2
        raise UsageError, "Cannot specify `--cask` when using `--json=v1`!" if !v2 && args.cask?

        formulae, casks = json_packages(all_packages, include_casks: v2)

        formula_data = if args.variations?
          formulae.map(&:to_hash_with_variations)
        else
          formulae.map(&:to_hash)
        end
        unless v2
          puts JSON.pretty_generate(formula_data)
          return
        end

        cask_data = args.variations? ? casks.map(&:to_hash_with_variations) : casks.map(&:to_h)
        puts JSON.pretty_generate("formulae" => formula_data, "casks" => cask_data)
      end

      sig {
        params(all_packages: T::Boolean, include_casks: T::Boolean)
          .returns([T::Array[Formula], T::Array[Cask::Cask]])
      }
      def json_packages(all_packages, include_casks:)
        if all_packages || args.installed?
          formulae = if args.cask?
            []
          elsif all_packages
            Formula.all.sort
          else
            Formula.installed.sort
          end
          casks = if !include_casks || args.formula?
            []
          elsif all_packages
            require "cask/cask"
            Cask::Cask.all.sort_by(&:full_name)
          else
            Cask::Caskroom.casks.sort_by(&:full_name)
          end
        else
          packages = named_info_packages(only: include_casks ? args.only_formula_or_cask : :formula)
          formulae = packages.grep(Formula)
          casks = packages.grep(Cask::Cask)
        end
        [formulae, casks]
      end
    end
  end
end
