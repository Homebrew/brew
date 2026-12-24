# typed: strict
# frozen_string_literal: true

module Homebrew
  module TestBot
    class Formulae
      sig { params(dependency: Dependency, dependency_name: String).returns(T::Boolean) }
      def dependency_name_match?(dependency, dependency_name)
        return true if dependency.name == dependency_name
        return false if Utils.tap_from_full_name(dependency.name).present?
        return false if Utils.tap_from_full_name(dependency_name).present?

        Utils.name_from_full_name(dependency.name) == Utils.name_from_full_name(dependency_name)
      end

      private

      sig {
        params(name: String, previous_formula_paths: T::Hash[String, Pathname], spec: Symbol).returns(Formula)
      }
      def dependency_impact_formula(name, previous_formula_paths:, spec: :stable)
        path = previous_formula_paths[name.delete_prefix("homebrew/core/")]
        if path.nil?
          begin
            formula = Formulary.factory(name, spec)
            path = previous_formula_paths[formula.full_name]
            return formula if path.nil?
          rescue FormulaUnavailableError => e
            raise unless e.instance_of?(FormulaUnavailableError)
            raise if Utils.tap_from_full_name(name).present?

            path = previous_formula_paths.values.find { |previous_path| previous_path.basename(".rb").to_s == name }
            raise if path.nil?
          end
        end

        @previous_dependency_formulae[[path, spec]] ||= Formulary.from_contents(
          path.basename(".rb").to_s, path,
          Utils.safe_popen_read(
            git.to_s, "-C", repository, "show", "origin/HEAD:#{path.relative_path_from(repository)}"
          ),
          spec
        )
      end

      sig {
        params(dependencies: T::Array[Dependency], previous_formula_paths: T::Hash[String, Pathname])
          .returns(T::Array[String])
      }
      def recursive_runtime_dependency_names(dependencies, previous_formula_paths: {})
        dependencies = dependencies.reject { |dep| dep.build? || dep.optional? || dep.test? }
        traversed = Set.new
        names = Set.new
        while (dep = dependencies.shift)
          dep_f = dependency_impact_formula(dep.name, previous_formula_paths:)
          next unless traversed.add?(dep.dup_with_formula_name(dep_f))

          names.add(dep_f.full_name)
          build = BuildOptions.new(dep.options, dep_f.options)
          dep_f.deps.each do |child|
            next if child.build?

            unless child.required?
              if build.any_args_or_options?
                next if build.without?(child)
              elsif !child.recommended?
                next
              end
            end

            dependencies << child
          end
        end
        names.to_a
      end
    end
  end
end
