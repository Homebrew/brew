# typed: strict
# frozen_string_literal: true

module Homebrew
  module CLI
    class Parser
      sig { void }
      def cask_options
        self.class.global_cask_options.each do |args|
          options = T.cast(args.pop, T::Hash[Symbol, String])
          send(*args, **options)
          conflicts "--formula", args[1]
        end
        @cask_options = true
      end

      sig { params(bottles: T::Boolean).void }
      def formula_options(bottles: false)
        @formula_options = true
        @formula_options_bottles = bottles
      end

      private

      sig { params(argv: T::Array[String], help: T::Boolean).returns(T::Array[[String, Options]]) }
      def options_by_formula(argv, help:)
        argv, non_options = split_non_options(argv)

        install_command, flags = install_command_options(argv, help:)
        return [] if install_command && flags.empty?

        named_args = argv.reject { |arg| arg.start_with?("-") } + non_options
        spec = if argv.include?("--HEAD")
          :head
        else
          :stable
        end
        # homebrew/core formulae cannot define options, so defer their inflation until command execution.
        api_formula_cache_contents = cached_formula_names unless named_args.empty?

        # Only lowercase names, not paths, bottle filenames or URLs
        named_args.filter_map do |arg|
          next if arg.match?(HOMEBREW_CASK_TAP_CASK_REGEX)

          next if api_formula?(arg, api_formula_cache_contents)

          formula_for_options(arg, spec, flags:, install_command:)
        rescue Homebrew::UntrustedTapError
          next if help

          Homebrew::Trust.print_incomplete_plan(named_args) if install_command && option_passed?("dry_run")
          raise
        rescue FormulaUnavailableError, FormulaSpecificationError
          nil
        end.uniq(&:first)
      end

      sig { params(argv: T::Array[String], help: T::Boolean).returns([T::Boolean, T::Array[String]]) }
      def install_command_options(argv, help:)
        install_command = !help && %w[install reinstall upgrade].include?(@command_name) &&
                          Homebrew.running_command == @command_name
        flags = argv.select { |arg| arg.start_with?("--") }
        # Installation can resolve the packages after parsing if all options are already known.
        return [install_command, flags] if install_command && flags.empty?

        check_conflicts if install_command
        [install_command, flags]
      end

      sig {
        params(arg: String, spec: Symbol, flags: T::Array[String], install_command: T::Boolean)
          .returns(T.nilable([String, Options]))
      }
      def formula_for_options(arg, spec, flags:, install_command:)
        bottle = Formulary::FromBottleLoader.from_path(arg) if @formula_options_bottles
        installing = install_command && !option_passed?("dry_run")
        formula = Formulary.with_context(metadata_only: true) do
          if bottle
            bottle.get_formula(spec, flags:)
          elsif installing
            Homebrew::Trust.with_formula_options(arg, ask: !option_passed?("no_ask")) do
              Formulary.factory(arg, spec, flags:)
            end
          else
            Formulary.factory(arg, spec, flags:)
          end
        end
        [formula.name, formula.options]
      rescue FormulaUnreadableErrorModule
        require "formulary/from_prism_loader"

        options = Formulary::FromPrismLoader.literal_options(bottle || Formulary.loader_for(arg, warn: false))
        return options if bottle || !installing || Context.current.metadata_only? || Homebrew::EnvConfig.disable_load_formula?
        return options if options && (flags - options.last.as_flags).empty?

        # Computed options require the trusted install loader, outside temporary option-parsing trust.
        return options unless Homebrew::Trust.trusted?(:formula, arg)

        formula = Formulary.factory(arg, spec, flags:)
        [formula.name, formula.options]
      end

      sig { returns(T.nilable(T::Array[String])) }
      def cached_formula_names
        return if Homebrew::EnvConfig.no_install_from_api?

        %w[formula_names.txt formula_aliases.txt].filter_map do |file|
          path = Homebrew::API::HOMEBREW_CACHE_API/file
          path.read if path.file?
        end
      end

      sig { params(arg: String, api_formula_cache_contents: T.nilable(T::Array[String])).returns(T::Boolean) }
      def api_formula?(arg, api_formula_cache_contents)
        return false unless api_formula_cache_contents

        api_formula_name = arg[HOMEBREW_DEFAULT_TAP_FORMULA_REGEX, :name]
        return false unless api_formula_name
        return true if arg != api_formula_name

        api_formula_pattern = /^#{Regexp.escape(api_formula_name)}(?:\||$)/
        return true if api_formula_cache_contents.any? { |contents| contents.match?(api_formula_pattern) }

        Homebrew::API::Internal.formula_hashes_cached? &&
          (Homebrew::API.formula_name?(api_formula_name) ||
           Homebrew::API.formula_aliases.key?(api_formula_name) ||
           Homebrew::API.formula_renames.key?(api_formula_name))
      end
    end
  end
end
