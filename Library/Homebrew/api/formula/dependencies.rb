# typed: strict
# frozen_string_literal: true

module Homebrew
  module API
    module Formula
      module FormulaStructGenerator
        module_function

        DependencyHash = T.type_alias do
          T::Hash[
            # Keys are strings of the dependency type (e.g. "dependencies", "build_dependencies")
            String,
            # Values are arrays of either:
            T::Array[
              T.any(
                # Formula name: "foo"
                String,
                # Hash like { "foo" => :build } or { "foo" => [:build, :test] }
                T::Hash[
                  String,
                  T.any(Symbol, T::Array[Symbol]),
                ],
                # Hash like { since: :big_sur } for uses_from_macos_bounds
                T::Hash[Symbol, Symbol],
              ),
            ],
          ]
        end

        sig {
          params(deps_hash: T.nilable(DependencyHash), requirements_array: T.nilable(RequirementsArray), spec: Symbol)
            .returns([T::Array[FormulaStruct::DependsOnArgs], T::Array[FormulaStruct::UsesFromMacOSArgs]])
        }
        def process_dependencies_and_requirements(deps_hash, requirements_array, spec)
          deps, uses_from_macos = if deps_hash.present?
            deps_hash = symbolize_dependency_hash(deps_hash)
            [process_dependencies(deps_hash), process_uses_from_macos(deps_hash)]
          else
            [[], []]
          end

          requirements = if requirements_array.present?
            process_requirements(requirements_array, spec)
          else
            []
          end

          [deps + requirements, uses_from_macos]
        end

        # Convert from { "dependencies" => ["foo", { "bar" => "build" }, { "baz" => ["build", "test"] }] }
        #           to { "dependencies" => ["foo", { "bar" => :build }, { "baz" => [:build, :test] }] }
        sig { params(hash: DependencyHash).returns(DependencyHash) }
        def symbolize_dependency_hash(hash)
          hash = hash.dup

          if (uses_from_macos_bounds = hash["uses_from_macos_bounds"])
            uses_from_macos_bounds =
              T.cast(uses_from_macos_bounds, T::Array[T::Hash[T.any(String, Symbol), T.any(String, Symbol)]])
            hash["uses_from_macos_bounds"] = uses_from_macos_bounds.map do |bound|
              bound.to_h { |key, value| [key.to_sym, value.to_sym] }
            end
          end

          hash.transform_values do |deps|
            deps.map do |dep|
              next dep unless dep.is_a?(Hash)

              dep.transform_values do |types|
                case types
                when Array
                  types.map(&:to_sym)
                else
                  types.to_sym
                end
              end
            end
          end
        end

        sig { params(deps_hash: DependencyHash).returns(T::Array[FormulaStruct::DependsOnArgs]) }
        def process_dependencies(deps_hash)
          no_linkage_names = deps_hash.fetch("no_linkage_dependencies", [])
          dependencies = deps_hash.fetch("dependencies", []).uniq.map do |dep|
            next dep unless no_linkage_names.include?(dep)

            { dep => :no_linkage }
          end
          types = [:build, :test, :recommended, :optional]
          dependencies + types.flat_map { |type| deps_hash.fetch("#{type}_dependencies", []) }.uniq.map do |dep|
            tags = types.select { |type| deps_hash.fetch("#{type}_dependencies", []).include?(dep) }
            tags << :no_linkage if no_linkage_names.include?(dep)

            { dep => (tags.one? ? tags.fetch(0) : tags) }
          end
        end

        sig { params(deps_hash: DependencyHash).returns(T::Array[FormulaStruct::UsesFromMacOSArgs]) }
        def process_uses_from_macos(deps_hash)
          uses_from_macos = deps_hash.fetch("uses_from_macos", [])

          uses_from_macos_bounds = deps_hash.fetch("uses_from_macos_bounds", [])
          uses_from_macos_bounds = T.cast(uses_from_macos_bounds, T::Array[T::Hash[Symbol, Symbol]])

          uses_from_macos.zip(uses_from_macos_bounds).map do |entry, bounds|
            bounds ||= {}
            bounds = bounds.transform_keys(&:to_sym).transform_values(&:to_sym)

            if entry.is_a?(Hash)
              # The key is the dependency name, the value is the dep type. Only the type should be a symbol
              entry = entry.deep_transform_values(&:to_sym)
              # When passing both a dep type and bounds, uses_from_macos expects them both in the first argument
              entry = entry.merge(bounds)
              [entry, {}]
            else
              [entry, bounds]
            end
          end
        end
      end
    end
  end
end
