# typed: strict
# frozen_string_literal: true

module Homebrew
  module Completions
    ZSH_NAMED_ARGS_COMPLETION_FUNCTION_MAPPING = T.let({
      formula:           "__brew_formulae",
      installed_formula: "__brew_installed_formulae",
      outdated_formula:  "__brew_outdated_formulae",
      cask:              "__brew_casks",
      installed_cask:    "__brew_installed_casks",
      outdated_cask:     "__brew_outdated_casks",
      tap:               "__brew_any_tap",
      installed_tap:     "__brew_installed_taps",
      command:           "__brew_commands",
      diagnostic_check:  "__brew_diagnostic_checks",
      file:              "__brew_formulae_or_ruby_files",
      service:           "__brew_services",
    }.freeze, T::Hash[Symbol, String])

    sig { params(command: String).returns(T.nilable(String)) }
    def self.zsh_command_description(command)
      description = Commands.command_description(command, short: true)
      return if description.blank?

      "'#{command}:#{format_description(description)}'"
    end

    sig { params(opt: String).returns(String) }
    def self.format_zsh_argument(opt)
      if opt.start_with?("- ")
        opt
      else
        "'#{opt}'"
      end
    end

    sig { params(command: String).returns(T.nilable(String)) }
    def self.generate_zsh_subcommand_completion(command)
      return unless command_gets_completions? command

      subcommands = Commands.command_subcommands(command)
      return generate_zsh_nested_subcommand_completion(command, subcommands) if subcommands.present?

      options = command_options(command)
      options = generate_zsh_arguments(command, options, Commands.named_args_type(command))

      arguments = options.map! { |opt| format_zsh_argument(opt) }.join(" \\\n    ")
      <<~COMPLETION
        # brew #{command}
        _brew_#{Commands.method_name command}() {
          _arguments \\
            #{arguments}
        }
      COMPLETION
    end

    sig {
      params(
        command: String,
        options: T::Hash[String, String],
        types:   T.nilable(T::Array[T.any(Symbol, String)]),
      ).returns(T::Array[String])
    }
    def self.generate_zsh_arguments(command, options, types)
      options = options.dup

      args_options = []
      if types
        named_args_strings, named_args_types = types.partition { |type| type.is_a? String }

        T.cast(named_args_types, T::Array[Symbol]).each do |type|
          next unless ZSH_NAMED_ARGS_COMPLETION_FUNCTION_MAPPING.key? type

          args_options << "- #{type}"
          option_name = type.to_s.gsub(/(?:installed|outdated)_/, "")
          opt = "--#{option_name}"
          if options.key?(opt)
            desc = options[opt]

            if desc.blank?
              args_options << opt
            else
              conflicts = generate_zsh_option_exclusions(command, opt)
              args_options << "#{conflicts}#{opt}[#{format_description desc}]"
            end

            options.delete(opt)
          end
          args_options << "*:#{type}:#{ZSH_NAMED_ARGS_COMPLETION_FUNCTION_MAPPING[type]}"
        end

        if named_args_strings.any?
          args_options << "- subcommand"
          args_options << "*:subcommand:(#{named_args_strings.join(" ")})"
        end
      end

      options = options.sort.map do |opt, desc|
        next opt if desc.blank?

        conflicts = generate_zsh_option_exclusions(command, opt)
        "#{conflicts}#{opt}[#{format_description desc}]"
      end
      options += args_options

      options
    end

    sig { params(command: String, option: String).returns(String) }
    def self.generate_zsh_option_exclusions(command, option)
      conflicts = Commands.option_conflicts(command, option.gsub(/^--?/, ""))
      return "" if conflicts.blank?

      conflict_flags = conflicts.map do |conflict|
        next "-#{conflict}" if conflict.size <= 1

        "--#{conflict}"
      end.join(" ")
      "(#{conflict_flags})"
    end

    sig { params(commands: T::Array[String]).returns(String) }
    def self.generate_zsh_completion_file(commands)
      commands -= Commands.internal_commands_aliases

      variables = Variables.new(
        aliases:                      Commands::HOMEBREW_INTERNAL_COMMAND_ALIASES.filter_map do |alias_cmd, command|
          alias_cmd = "'#{alias_cmd}'" if alias_cmd.start_with? "-"
          command = "'#{command}'" if command.start_with? "-"
          "#{alias_cmd} #{command}"
        end,

        builtin_command_descriptions: commands.filter_map do |command|
          next if Commands::HOMEBREW_INTERNAL_COMMAND_ALIASES.key? command
          next if command_hidden_from_manpage?(command)

          zsh_command_description(command)
        end,

        maintainer_descriptions:      commands.filter_map do |command|
          next unless command_hidden_from_manpage?(command)

          zsh_command_description(command)
        end,

        completion_functions:         commands.filter_map do |command|
          generate_zsh_subcommand_completion command
        end,
      )

      ERB.new((TEMPLATE_DIR/"zsh.erb").read, trim_mode: ">").result(variables.instance_eval { binding })
    end
  end
end
