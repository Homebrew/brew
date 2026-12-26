# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class Uses
      private

      sig {
        params(use_runtime_dependents: T::Boolean, used_formulae: T::Array[T.any(Formula, UnavailableFormula)])
          .returns(T::Array[T.any(Formula, CaskDependent)])
      }
      def intersection_of_dependents(use_runtime_dependents, used_formulae)
        recursive = args.recursive?
        show_formulae_and_casks = !args.formula? && !args.cask?
        includes, ignores = args_includes_ignores(args)

        deps = []
        if use_runtime_dependents
          # We can only get here if `used_formulae_missing` is false, thus there are no UnavailableFormula.
          used_formulae = T.cast(used_formulae, T::Array[Formula])
          if show_formulae_and_casks || args.formula?
            all_dependents = used_formulae.map(&:runtime_installed_formula_dependents)
            common_dependents = all_dependents.drop(1).reduce(all_dependents.fetch(0)) do |common, dependents|
              common & dependents
            end
            deps += common_dependents.select(&:any_version_installed?)
          end
          if show_formulae_and_casks || args.cask?
            deps += select_used_dependents(
              dependents(Cask::Caskroom.casks),
              used_formulae, recursive, includes, ignores
            )
          end

          deps
        else
          names, tokens = recursive_core_dependents(used_formulae) if recursive && !args.installed?

          if show_formulae_and_casks || args.formula?
            formulae = if args.installed?
              Formula.installed
            else
              core_names = names || core_names_naming(used_formulae, recursive, CoreTap.instance) do |texts|
                Homebrew::API::Internal.formula_names_including(texts)
              end
              core_names ||= Formula.core_names
              Formula.all(core_names:)
            end
            deps.concat(formulae)
          end
          if show_formulae_and_casks || args.cask?
            casks = if args.installed?
              Cask::Caskroom.casks
            else
              core_tokens = tokens || core_names_naming(used_formulae, recursive, CoreCaskTap.instance) do |texts|
                Homebrew::API::Internal.cask_tokens_including(texts)
              end
              core_tokens ||= CoreCaskTap.instance.cask_tokens
              Cask::Cask.all(core_tokens:)
            end
            deps.concat(casks)
          end

          if args.missing?
            deps.reject!(&:any_version_installed?)
            ignores.delete(:satisfied?)
          end

          select_used_dependents(dependents(deps), used_formulae, recursive, includes, ignores)
        end
      end

      sig {
        params(
          dependents:    T::Array[T.any(Formula, CaskDependent)],
          used_formulae: T::Array[T.any(Formula, UnavailableFormula)],
          recursive:     T::Boolean,
          includes:      T::Array[Symbol],
          ignores:       T::Array[Symbol],
        ).returns(T::Array[T.any(Formula, CaskDependent)])
      }
      def select_used_dependents(dependents, used_formulae, recursive, includes, ignores)
        dependents.select do |d|
          deps = if recursive
            recursive_dep_includes(d, includes, ignores)
          else
            select_includes(d.deps, ignores, includes)
          end

          used_formulae.all? do |ff|
            deps.any? do |dep|
              match = case dep
              when Dependency
                dep.to_formula.full_name == ff.full_name if dep.name.include?("/")
              when Requirement
                nil
              else
                T.absurd(dep)
              end
              next match unless match.nil?

              dep.name == ff.name
            end
          rescue FormulaUnavailableError
            # Silently ignore this case as we don't care about things used in
            # taps that aren't currently tapped.
            next
          end
        end
      end
    end
  end
end
