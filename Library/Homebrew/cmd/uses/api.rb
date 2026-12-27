# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class Uses
      private

      DEPENDENCY_KEYS = %w[
        stable_dependencies stable_uses_from_macos head_dependencies head_uses_from_macos
        depends_on_args language_variations
      ].freeze
      private_constant :DEPENDENCY_KEYS

      # A formula or cask can only list a used formula as a direct dependency if
      # its API data has its name, or one of its aliases or old names, as a JSON
      # string on its own or after a tap, so only those need loading.
      sig {
        params(
          used_formulae:   T::Array[T.any(Formula, UnavailableFormula)],
          recursive:       T::Boolean,
          core_tap:        Tap,
          names_including: T.proc.params(texts: T::Array[String]).returns(T.nilable(T::Array[String])),
        ).returns(T.nilable(T::Array[String]))
      }
      def core_names_naming(used_formulae, recursive, core_tap, &names_including)
        return if recursive || !dependencies_in_api_data?(core_tap)
        return if implicit_dependency_names.intersect?(used_formulae.to_set(&:name))

        aliases = Homebrew::API::Internal.formula_aliases
        renames = Homebrew::API::Internal.formula_renames
        names = used_formulae.map do |formula|
          other_names = aliases.select { |_, name| name == formula.name }.keys +
                        renames.select { |_, name| name == formula.name }.keys
          yield([formula.name, *other_names].flat_map { |name| ["\"#{name}\"", "/#{name}\""] })
        end
        present_names = names.compact
        return if present_names.length != names.length

        present_names.reduce { |common, more| common & more }
      end

      # Names of the core formulae and tokens of the core casks whose API data leads
      # to every used formula through other core formulae, the only packages that core
      # packages can depend on.
      sig {
        params(used_formulae: T::Array[T.any(Formula, UnavailableFormula)])
          .returns(T.nilable(T::Array[T.nilable(T::Array[String])]))
      }
      def recursive_core_dependents(used_formulae)
        return unless [CoreTap, CoreCaskTap].all? { |tap| dependencies_in_api_data?(tap.instance) }

        formula_dependents = dependents_by_name(Homebrew::API::Internal.formula_hashes)
        cask_dependents = dependents_by_name(Homebrew::API::Internal.cask_hashes)
        name_sets = used_formulae.map do |formula|
          names = Set[formula.name]
          queue = names.to_a
          while (name = queue.shift)
            queue.concat(formula_dependents.fetch(name, []).select { |dependent| names.add?(dependent) })
          end
          names
        end
        implicit_names = implicit_dependency_names
        return if name_sets.any? { |names| names.intersect?(implicit_names) }

        [formula_dependents, cask_dependents].map do |dependents|
          name_sets.map { |names| names.flat_map { |name| dependents.fetch(name, []) }.uniq }
                   .reduce { |common, more| common & more }
        end
      end

      # Maps formula names to the packages whose API data lists them as dependencies.
      sig {
        params(hashes: T::Hash[String, T::Hash[String, T.anything]]).returns(T::Hash[String, T::Array[String]])
      }
      def dependents_by_name(hashes)
        current_names = Homebrew::API::Internal.formula_aliases.merge(Homebrew::API::Internal.formula_renames)
        hashes.each_with_object({}) do |(dependent, hash), dependents|
          dependency_names(hash.values_at(*DEPENDENCY_KEYS)).each do |dep|
            name = Utils.name_from_full_name(dep)
            (dependents[current_names.fetch(name, name)] ||= []) << dependent
          end
        end
      end

      # Every string in the API's dependency data, so a few aren't names, leaving out
      # dependencies that are only for building or testing unless they are included.
      sig { params(data: T.anything).returns(T::Array[String]) }
      def dependency_names(data)
        case data
        when String then [data]
        when Array then data.flat_map { |value| dependency_names(value) }
        when Hash
          data.flat_map do |name, value|
            tags = Array(value)
            next [] if tags.any? && tags.all? do |tag|
              (tag == ":build" && !args.include_build?) || (tag == ":test" && !args.include_test?)
            end

            [name, *dependency_names(value)]
          end
        else []
        end
      end

      # Names of dependencies that aren't in the API data because some systems add one
      # to every formula or, as build and test dependencies, some downloads need them.
      sig { returns(T::Set[String]) }
      def implicit_dependency_names
        DependencyCollector.new.implicit_dependency_names(downloads: args.include_build? || args.include_test?)
      end

      # A tapped core tap is read instead of the API data.
      sig { params(core_tap: Tap).returns(T::Boolean) }
      def dependencies_in_api_data?(core_tap)
        !args.include_implicit? && !core_tap.installed? && !Homebrew::EnvConfig.no_install_from_api?
      end
    end
  end
end
