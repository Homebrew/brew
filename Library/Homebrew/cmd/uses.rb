# typed: strict
# frozen_string_literal: true

require "abstract_command"
require "formula"
require "cask/cask"
require "cask/caskroom"
require "dependencies_helpers"

module Homebrew
  module Cmd
    # `brew uses foo bar` returns formulae that use both foo and bar
    # If you want the union, run the command twice and concatenate the results.
    # The intersection is harder to achieve with shell tools.
    class Uses < AbstractCommand
      include DependenciesHelpers

      class UnavailableFormula < T::Struct
        const :name, String
        const :full_name, String
      end

      cmd_args do
        description <<~EOS
          Show formulae and casks that specify <formula> as a dependency; that is, show dependents
          of <formula>. When given multiple formula arguments, show the intersection
          of formulae that use <formula>. By default, `uses` shows all formulae and casks that
          specify <formula> as a required or recommended dependency for their stable builds.

          *Note:* `--missing` and `--skip-recommended` have precedence over `--include-*`.
        EOS
        switch "--recursive",
               description: "Resolve more than one level of dependencies."
        switch "--installed",
               description: "Only list formulae and casks that are currently installed."
        switch "--missing",
               description: "Only list formulae and casks that are not currently installed."
        switch "--eval-all",
               description: "Evaluate all available formulae and casks, whether installed or not, to show " \
                            "their dependents.",
               env:         :eval_all,
               replacement: "the default trusted-tap behaviour",
               odisabled:   true
        switch "--include-implicit",
               description: "Include formulae that have <formula> as an implicit dependency for " \
                            "downloading and unpacking source files."
        switch "--include-build",
               description: "Include formulae that specify <formula> as a `:build` dependency."
        switch "--include-test",
               description: "Include formulae that specify <formula> as a `:test` dependency."
        switch "--include-optional",
               description: "Include formulae that specify <formula> as an `:optional` dependency."
        switch "--skip-recommended",
               description: "Skip all formulae that specify <formula> as a `:recommended` dependency."
        switch "--formula", "--formulae",
               description: "Include only formulae."
        switch "--cask", "--casks",
               description: "Include only casks."

        conflicts "--formula", "--cask"
        conflicts "--installed", "--eval-all"
        conflicts "--missing", "--installed"

        named_args :formula, min: 1
      end

      sig { override.void }
      def run
        Formulary.enable_factory_cache!

        used_formulae_missing = false
        used_formulae = begin
          args.named.to_formulae
        rescue FormulaUnavailableError => e
          opoo e
          used_formulae_missing = true
          # If the formula doesn't exist: fake the needed formula object name.
          args.named.map { |name| UnavailableFormula.new name:, full_name: name }
        end

        use_runtime_dependents = args.installed? &&
                                 !used_formulae_missing &&
                                 !args.include_implicit? &&
                                 !args.include_build? &&
                                 !args.include_test? &&
                                 !args.include_optional? &&
                                 !args.skip_recommended?

        uses = intersection_of_dependents(use_runtime_dependents, used_formulae)

        return if uses.empty?

        puts Formatter.columns(uses.map(&:full_name).sort)
        odie "Missing formulae should not have dependents!" if used_formulae_missing
      end

      private

      DEPENDENCY_KEYS = %w[
        stable_dependencies stable_uses_from_macos head_dependencies head_uses_from_macos
        depends_on_args language_variations
      ].freeze
      private_constant :DEPENDENCY_KEYS

      sig {
        params(use_runtime_dependents: T::Boolean, used_formulae: T::Array[T.any(Formula, UnavailableFormula)])
          .returns(T::Array[T.any(Formula, CaskDependent)])
      }
      def intersection_of_dependents(use_runtime_dependents, used_formulae)
        recursive = args.recursive?
        only = args.only_formula_or_cask
        show_formulae = only != :cask
        show_casks = only != :formula
        includes, ignores = args_includes_ignores(args)

        deps = []
        if use_runtime_dependents
          # We can only get here if `used_formulae_missing` is false, thus there are no UnavailableFormula.
          used_formulae = T.cast(used_formulae, T::Array[Formula])
          deps.concat(runtime_formula_dependents(used_formulae)) if show_formulae
          if show_casks
            deps += select_used_dependents(
              dependents(Cask::Caskroom.casks),
              used_formulae, recursive, includes, ignores
            )
          end

          return deps
        end

        names, tokens = recursive_core_dependents(used_formulae) if recursive && !args.installed?

        if show_formulae
          formulae = formula_candidates(used_formulae, names, recursive:)
          deps.concat(formulae)
        end
        if show_casks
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

      sig {
        params(used_formulae: T::Array[T.any(Formula, Homebrew::Cmd::Uses::UnavailableFormula)],
               names: T.nilable(T::Array[String]), recursive: T::Boolean)
          .returns(T::Array[Formula])
      }
      def formula_candidates(used_formulae, names, recursive:)
        if args.installed?
          Formula.installed
        else
          core_names = names || core_names_naming(used_formulae, recursive, CoreTap.instance) do |texts|
            Homebrew::API::Internal.formula_names_including(texts)
          end
          core_names ||= Formula.core_names
          Formula.all(core_names:)
        end
      end

      sig { params(used_formulae: T::Array[Formula]).returns(T::Array[Formula]) }
      def runtime_formula_dependents(used_formulae)
        all_dependents = used_formulae.map(&:runtime_installed_formula_dependents)
        common_dependents = all_dependents.drop(1).reduce(all_dependents.fetch(0)) do |common, dependents|
          common & dependents
        end
        common_dependents.select(&:any_version_installed?)
      end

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
                # Unreachable: `deps` only contains `Dependency` objects.
                # simplecov:disable
                nil
                # simplecov:enable
              else
                # simplecov:disable
                T.absurd(dep)
                # simplecov:enable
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
