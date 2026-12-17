# typed: strict
# frozen_string_literal: true

module Homebrew
  module Completions
    FISH_NAMED_ARGS_COMPLETION_FUNCTION_MAPPING = T.let({
      formula:           "__fish_brew_suggest_formulae_all",
      installed_formula: "__fish_brew_suggest_formulae_installed",
      outdated_formula:  "__fish_brew_suggest_formulae_outdated",
      cask:              "__fish_brew_suggest_casks_all",
      installed_cask:    "__fish_brew_suggest_casks_installed",
      outdated_cask:     "__fish_brew_suggest_casks_outdated",
      tap:               "__fish_brew_suggest_taps_installed",
      installed_tap:     "__fish_brew_suggest_taps_installed",
      command:           "__fish_brew_suggest_commands",
      diagnostic_check:  "__fish_brew_suggest_diagnostic_checks",
      service:           "__fish_brew_suggest_services",
    }.freeze, T::Hash[Symbol, String])

    sig { params(command: String).returns(T.nilable(String)) }
    def self.generate_fish_subcommand_completion(command)
      command_description = format_description Commands.command_description(command, short: true).to_s, fish: true
      lines = if COMPLETIONS_EXCLUSION_LIST.include?(command) ||
                 Commands::HOMEBREW_INTERNAL_COMMAND_ALIASES.key?(command)
        []
      elsif command_hidden_from_manpage?(command)
        ["complete -f -c brew -n 'not __fish_brew_command; and set -q HOMEBREW_DEVELOPER' " \
         "-a '#{command}' -d '#{command_description}'"]
      else
        ["__fish_brew_complete_cmd '#{command}' '#{command_description}'"]
      end
      return unless command_gets_completions? command

      subcommands = Commands.command_subcommands(command)
      return generate_fish_nested_subcommand_completion(command, subcommands) if subcommands.present?

      options = command_options(command).sort.filter_map do |opt, desc|
        arg_line = "__fish_brew_complete_arg '#{command}' -l #{opt.sub(/^-+/, "")}"
        arg_line += " -d '#{format_description desc, fish: true}'" if desc.present?
        arg_line
      end

      subcommands = []
      named_args = []
      if (types = Commands.named_args_type(command))
        named_args_strings, named_args_types = types.partition { |type| type.is_a? String }

        T.cast(named_args_types, T::Array[Symbol]).each do |type|
          next unless FISH_NAMED_ARGS_COMPLETION_FUNCTION_MAPPING.key? type

          named_arg_function = FISH_NAMED_ARGS_COMPLETION_FUNCTION_MAPPING[type]
          named_arg_prefix = "__fish_brew_complete_arg '#{command}; and not __fish_seen_argument"

          formula_option = command_options(command).key?("--formula")
          cask_option = command_options(command).key?("--cask")

          named_args << if formula_option && cask_option && type.to_s.end_with?("formula")
            "#{named_arg_prefix} -l cask -l casks' -a '(#{named_arg_function})'"
          elsif formula_option && cask_option && type.to_s.end_with?("cask")
            "#{named_arg_prefix} -l formula -l formulae' -a '(#{named_arg_function})'"
          else
            "__fish_brew_complete_arg '#{command}' -a '(#{named_arg_function})'"
          end
        end

        named_args_strings.each do |subcommand|
          subcommands << "__fish_brew_complete_sub_cmd '#{command}' '#{subcommand}'"
        end
      end

      lines += subcommands + options + named_args
      completion_body = lines.join("\n").chomp
      "#{completion_body}\n"
    end

    sig {
      params(command: String, types: T.nilable(T::Array[T.any(Symbol, String)]),
             subcommand: T.nilable(String)).returns(T::Array[String])
    }
    def self.generate_fish_named_args(command, types, subcommand: nil)
      named_args = []
      return named_args if types.blank?

      named_args_strings, named_args_types = types.partition { |type| type.is_a? String }

      T.cast(named_args_types, T::Array[Symbol]).each do |type|
        next unless FISH_NAMED_ARGS_COMPLETION_FUNCTION_MAPPING.key? type

        named_arg_function = FISH_NAMED_ARGS_COMPLETION_FUNCTION_MAPPING[type]
        if subcommand
          named_args << "__fish_brew_complete_sub_arg '#{command}' '#{subcommand}' -a '(#{named_arg_function})'"
          next
        end

        named_arg_prefix = "__fish_brew_complete_arg '#{command}; and not __fish_seen_argument"

        formula_option = command_options(command).key?("--formula")
        cask_option = command_options(command).key?("--cask")

        named_args << if formula_option && cask_option && type.to_s.end_with?("formula")
          "#{named_arg_prefix} -l cask -l casks' -a '(#{named_arg_function})'"
        elsif formula_option && cask_option && type.to_s.end_with?("cask")
          "#{named_arg_prefix} -l formula -l formulae' -a '(#{named_arg_function})'"
        else
          "__fish_brew_complete_arg '#{command}' -a '(#{named_arg_function})'"
        end
      end

      return named_args if subcommand

      named_args_strings.map do |named_arg_string|
        "__fish_brew_complete_sub_cmd '#{command}' '#{named_arg_string}'"
      end + named_args
    end

    sig { params(commands: T::Array[String]).returns(String) }
    def self.generate_fish_completion_file(commands)
      commands -= Commands.internal_commands_aliases

      variables = Variables.new(
        aliases:              Commands::HOMEBREW_INTERNAL_COMMAND_ALIASES.map do |alias_cmd, command|
          "        case '#{alias_cmd}'\n            echo '#{command}'"
        end,
        completion_functions: commands.filter_map do |command|
          generate_fish_subcommand_completion command
        end,
      )

      ERB.new((TEMPLATE_DIR/"fish.erb").read, trim_mode: ">").result(variables.instance_eval { binding })
    end
  end
end
