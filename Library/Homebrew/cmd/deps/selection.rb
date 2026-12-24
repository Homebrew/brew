# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class Deps
      private

      sig { returns(T::Array[T.any(Formula, Keg, Cask::Cask)]) }
      def input_formulae_and_casks
        named = args.named.to_formulae_and_casks
        brewfile = args.brewfile
        return named unless brewfile

        require "bundle/brewfile"
        require "cask/cask_loader"
        only = args.only_formula_or_cask
        from_brewfile = Homebrew::Bundle::Brewfile.read(file: brewfile_path(brewfile)).entries.filter_map do |e|
          case e.type
          when :brew then Formulary.resolve(e.name) if only != :cask
          when :cask then Cask::CaskLoader.load(e.name) if only != :formula
          end
        end
        (named + from_brewfile).uniq
      end

      # A bare `--brewfile` (no `=path`) yields `true` from OptionParser at
      # runtime; the generated RBI types it as `T.nilable(String)`, so accept
      # the wider type here and normalise `true`/`""` to the `nil` default.
      sig { params(value: T.nilable(T.any(String, TrueClass))).returns(T.nilable(String)) }
      def brewfile_path(value)
        value.presence if value.is_a?(String)
      end

      sig {
        params(formulae_or_casks: T::Array[T.any(Formula, Keg, Cask::Cask)])
          .returns(T::Array[T.any(Formula, CaskDependent)])
      }
      def sorted_dependents(formulae_or_casks)
        dependents(formulae_or_casks).sort_by(&:name)
      end

      sig { returns(T::Array[T.any(Formula, CaskDependent)]) }
      def installed_dependents
        case args.only_formula_or_cask
        when :formula
          sorted_dependents(Formula.installed)
        when :cask
          sorted_dependents(Cask::Caskroom.casks)
        else
          sorted_dependents(Formula.installed + Cask::Caskroom.casks)
        end
      end

      sig { params(deps: T::Array[T.any(Dependency, Requirement)]).void }
      def condense_requirements(deps)
        deps.select! { |dep| dep.is_a?(Dependency) } unless args.include_requirements?
        deps.select! { |dep| dep.is_a?(Requirement) || dep.installed? } if args.installed?
      end

      sig { params(dep: T.any(Requirement, Dependency)).returns(String) }
      def dep_display_name(dep)
        str = if dep.is_a? Requirement
          if args.include_requirements?
            ":#{dep.display_s}"
          else
            # This shouldn't happen, but we'll put something here to help debugging
            "::#{dep.name}"
          end
        elsif args.full_name?
          dep.to_formula.full_name
        else
          dep.name
        end

        if args.annotate?
          str = "#{str} " if args.tree?
          str = "#{str} [build]" if dep.build?
          str = "#{str} [test]" if dep.test?
          str = "#{str} [optional]" if dep.optional?
          str = "#{str} [recommended]" if dep.recommended?
          str = "#{str} [implicit]" if dep.implicit?
        end

        str
      end

      sig {
        params(dependency: T.any(Formula, CaskDependent), recursive: T::Boolean)
          .returns(T::Array[T.any(Dependency, Requirement)])
      }
      def deps_for_dependent(dependency, recursive: false)
        includes, ignores = args_includes_ignores(args)

        deps = dependency.runtime_dependencies if @use_runtime_dependencies

        if recursive
          deps ||= recursive_dep_includes(dependency, includes, ignores)
          reqs = if args.include_requirements?
            recursive_req_includes(dependency, includes, ignores)
          else
            Requirements.new
          end
        else
          deps ||= select_includes(dependency.deps, ignores, includes)
          reqs   = select_includes(dependency.requirements, ignores, includes)
        end

        deps + reqs.to_a
      end

      sig { params(dependents: T::Array[T.any(Formula, CaskDependent)]).void }
      def check_head_spec(dependents)
        headless = Utils::Text.to_sentence(
          dependents.select { it.is_a?(Formula) && it.active_spec_sym != :head },
          conjunction: "or",
        )
        opoo "No head spec for #{headless}, using stable spec instead" unless headless.empty?
      end
    end
  end
end
