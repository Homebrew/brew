# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class Deps
      private

      sig { params(dependents: T::Array[T.any(Formula, CaskDependent)], recursive: T::Boolean).void }
      def puts_deps(dependents, recursive: false)
        check_head_spec(dependents) if args.HEAD?
        dependents.each do |dependent|
          deps = deps_for_dependent(dependent, recursive:)
          condense_requirements(deps)
          deps.sort_by!(&:name)
          deps.map! { dep_display_name(it) }
          puts "#{dependent.full_name}: #{deps.join(" ")}"
        end
      end

      sig {
        params(
          formula:   T.any(Formula, CaskDependent),
          dep_graph: T::Hash[T.any(Formula, CaskDependent), T::Array[T.any(Dependency, Requirement)]],
          recursive: T::Boolean,
        ).void
      }
      def graph_deps(formula, dep_graph:, recursive:)
        return if dep_graph.key?(formula)

        dependables = dependables(formula)
        dep_graph[formula] = dependables
        return unless recursive

        dependables.each do |dep|
          next unless dep.is_a? Dependency

          graph_deps(Formulary.factory(dep.name),
                     dep_graph:,
                     recursive: true)
        end
      end

      sig { params(formula: T.any(Formula, CaskDependent)).returns(T::Array[T.any(Dependency, Requirement)]) }
      def dependables(formula)
        includes, ignores = args_includes_ignores(args)
        deps = @use_runtime_dependencies ? formula.runtime_dependencies : formula.deps
        deps = select_includes(deps, ignores, includes)
        reqs = select_includes(formula.requirements, ignores, includes) if args.include_requirements?
        reqs ||= []
        reqs + deps
      end

      sig {
        params(
          formula: T.any(Formula, CaskDependent),
          deps_seen: T::Hash[String, T::Boolean],
          prefix: String, recursive: T::Boolean
        ).void
      }
      def recursive_deps_tree(formula, deps_seen:, prefix:, recursive:)
        dependables = dependables(formula)
        max = dependables.length - 1
        deps_seen[formula.name] = true
        dependables.each_with_index do |dep, i|
          tree_lines = if i == max
            "└──"
          else
            "├──"
          end

          display_s = "#{tree_lines} #{dep_display_name(dep)}"

          # Detect circular dependencies and consider them a failure if present.
          is_circular = deps_seen.fetch(dep.name, false)
          pruned = args.prune? && deps_seen.include?(dep.name)
          if is_circular
            display_s = "#{display_s} (CIRCULAR DEPENDENCY)"
            Homebrew.failed = true
          elsif pruned
            display_s = "#{display_s} (PRUNED)"
          end

          puts "#{prefix}#{display_s}"

          next if !recursive || is_circular || pruned

          prefix_addition = if i == max
            "    "
          else
            "│   "
          end

          next unless dep.is_a? Dependency

          recursive_deps_tree(Formulary.factory(dep.name),
                              deps_seen:,
                              prefix:    prefix + prefix_addition,
                              recursive: true)
        end

        deps_seen[formula.name] = false
      end
    end
  end
end
