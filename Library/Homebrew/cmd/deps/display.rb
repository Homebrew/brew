# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class Deps
      sig { params(inputs: T::Array[T.any(Formula, Keg, Cask::Cask)]).void }
      def display_dependencies(inputs)
        configure_runtime_dependencies(inputs)

        recursive = !args.direct?

        if args.tree? || args.graph?
          dependents = graph_dependents(inputs)

          if args.graph?
            display_graph(dependents, recursive:)
          else
            display_tree(dependents, recursive:)
          end
          return
        elsif all_packages?
          puts_deps(sorted_dependents(Formula.all + Cask::Cask.all), recursive:)
          return
        elsif inputs.any? && args.for_each?
          puts_deps(sorted_dependents(inputs), recursive:)
          return
        end

        if inputs.empty?
          raise FormulaUnspecifiedError unless args.installed?

          puts_deps(installed_dependents, recursive:)
          return
        end

        dependents = dependents(inputs)
        check_head_spec(dependents) if args.HEAD?

        all_deps = dependents.map { deps_for_dependent(it, recursive:) }.reduce(args.union? ? :| : :&)
        condense_requirements(all_deps)
        all_deps.map! { dep_display_name(it) }.uniq!
        all_deps.sort! unless args.topological?
        puts all_deps
      end

      private

      sig { params(inputs: T::Array[T.any(Formula, Keg, Cask::Cask)]).returns(T::Array[T.any(Formula, CaskDependent)]) }
      def graph_dependents(inputs)
        if inputs.any?
          sorted_dependents(inputs)
        elsif args.installed?
          installed_dependents
        else
          raise FormulaUnspecifiedError
        end
      end

      sig { returns(T::Boolean) }
      def all_packages?
        args.no_named? && !args.installed? && !args.brewfile
      end

      sig { params(dependents: T::Array[T.any(Formula, CaskDependent)], recursive: T::Boolean).void }
      def display_tree(dependents, recursive:)
        check_head_spec(dependents) if args.HEAD?
        dependents.each do |d|
          puts d.full_name
          recursive_deps_tree(d, deps_seen: {}, prefix: "", recursive:)
          puts
        end
      end

      sig { params(inputs: T::Array[T.any(Formula, Keg, Cask::Cask)]).void }
      def configure_runtime_dependencies(inputs)
        if !args.installed? && !dependents(inputs).all?(&:any_version_installed?)
          not_using_runtime_dependencies_reason = "`--installed` was not passed"
          @use_runtime_dependencies = false
        end

        switches = %w[direct tree graph HEAD skip_recommended missing
                      include_implicit include_build include_test include_optional]
        option = switches.find { |arg| args.public_send("#{arg}?") }
        option ||= %w[os arch].find { |arg| args.public_send(arg) }
        if option
          not_using_runtime_dependencies_reason = "--#{option.tr("_", "-")} was passed"
          @use_runtime_dependencies = false
        end

        return if @use_runtime_dependencies || Homebrew::EnvConfig.no_env_hints?

        opoo <<~EOS
          `brew deps` is not the actual runtime dependencies because #{not_using_runtime_dependencies_reason}.
          This means dependencies may differ from a formula's declared dependencies.
          Hide these hints with `HOMEBREW_NO_ENV_HINTS=1` (see `man brew`).
        EOS
      end

      sig { params(dependents: T::Array[T.any(Formula, CaskDependent)], recursive: T::Boolean).void }
      def display_graph(dependents, recursive:)
        dep_graph = {}
        dependents.each { graph_deps(it, dep_graph:, recursive:) }

        edges = dep_graph.flat_map do |d, deps|
          deps.map do |dep|
            attributes = []
            attributes << "style = dotted" if dep.build?
            attributes << "arrowhead = empty" if dep.test?
            if dep.optional?
              attributes << "color = red"
            elsif dep.recommended?
              attributes << "color = green"
            end
            tags = dep.tags.map(&:inspect)
            comment = " # #{tags.join(", ")}" if tags.any?
            attribute_list = " [#{attributes.join(", ")}]" if attributes.any?
            "  \"#{d.name}\" -> \"#{dep}\"#{attribute_list}#{comment}"
          end
        end.join("\n")
        dot_code = "digraph {\n#{edges}\n}"
        if args.dot?
          puts dot_code
        else
          Utils::Browser.open "https://dreampuf.github.io/GraphvizOnline/##{ERB::Util.url_encode(dot_code)}"
        end
      end
    end
  end
end
