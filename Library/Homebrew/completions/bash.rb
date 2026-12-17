# typed: strict
# frozen_string_literal: true

module Homebrew
  module Completions
    BASH_NAMED_ARGS_COMPLETION_FUNCTION_MAPPING = T.let({
      formula:           "__brew_complete_formulae",
      installed_formula: "__brew_complete_installed_formulae",
      outdated_formula:  "__brew_complete_outdated_formulae",
      cask:              "__brew_complete_casks",
      installed_cask:    "__brew_complete_installed_casks",
      outdated_cask:     "__brew_complete_outdated_casks",
      tap:               "__brew_complete_tapped",
      installed_tap:     "__brew_complete_tapped",
      command:           "__brew_complete_commands",
      diagnostic_check:  '__brewcomp "${__HOMEBREW_DOCTOR_CHECKS=$(brew doctor --list-checks)}"',
      file:              "__brew_complete_files",
      service:           "__brew_complete_services",
    }.freeze, T::Hash[Symbol, String])

    sig { params(types: T.nilable(T::Array[T.any(Symbol, String)])).returns(String) }
    def self.generate_bash_named_args_completion(types)
      named_completion_string = ""
      return named_completion_string if types.blank?

      named_args_strings, named_args_types = types.partition { |type| type.is_a? String }

      T.cast(named_args_types, T::Array[Symbol]).each do |type|
        next unless BASH_NAMED_ARGS_COMPLETION_FUNCTION_MAPPING.key? type

        named_completion_string += "\n  #{BASH_NAMED_ARGS_COMPLETION_FUNCTION_MAPPING[type]}"
      end

      named_completion_string += "\n  __brewcomp \"#{named_args_strings.join(" ")}\"" if named_args_strings.any?
      named_completion_string
    end

    sig { params(command: String).returns(T.nilable(String)) }
    def self.generate_bash_subcommand_completion(command)
      return unless command_gets_completions? command

      subcommands = Commands.command_subcommands(command)
      return generate_bash_nested_subcommand_completion(command, subcommands) if subcommands.present?

      named_completion_string = generate_bash_named_args_completion(Commands.named_args_type(command))

      option_names = command_options(command).keys.sort.join("\n      ")
      <<~COMPLETION
        _brew_#{Commands.method_name command}() {
          local cur="${COMP_WORDS[COMP_CWORD]}"
          case "${cur}" in
            -*)
              __brewcomp "
              #{option_names}
              "
              return
              ;;
            *) ;;
          esac#{named_completion_string}
        }
      COMPLETION
    end

    sig { params(commands: T::Array[String]).returns(String) }
    def self.generate_bash_completion_file(commands)
      commands -= Commands.internal_commands_aliases

      variables = Variables.new(
        aliases:              Commands::HOMEBREW_INTERNAL_COMMAND_ALIASES.map do |alias_cmd, command|
          "#{alias_cmd}) echo \"#{command}\" ;;"
        end,
        completion_functions: commands.filter_map do |command|
          generate_bash_subcommand_completion command
        end,
        maintainer_commands:  commands.select { |command| command_hidden_from_manpage?(command) },
        function_mappings:    commands.filter_map do |command|
          next unless command_gets_completions? command

          "#{command}) _brew_#{Commands.method_name command} ;;"
        end,
      )

      ERB.new((TEMPLATE_DIR/"bash.erb").read, trim_mode: ">").result(variables.instance_eval { binding })
    end
  end
end
