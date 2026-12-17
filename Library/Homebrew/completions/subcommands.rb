# typed: strict
# frozen_string_literal: true

module Homebrew
  module Completions
    sig { params(subcommands: T::Array[Homebrew::CLI::Parser::Subcommand]).returns(T::Array[String]) }
    def self.subcommand_completion_names(subcommands)
      subcommands.flat_map { |subcommand| [subcommand.name, *subcommand.aliases] }
    end

    sig { params(command: String, subcommands: T::Array[Homebrew::CLI::Parser::Subcommand]).returns(String) }
    def self.generate_bash_nested_subcommand_completion(command, subcommands)
      top_level_options = command_options(command).keys.sort.join("\n          ")
      subcommand_names = subcommand_completion_names(subcommands).join(" ")
      subcommand_cases = subcommands.map do |subcommand|
        case_pattern = ([subcommand.name] + subcommand.aliases).join("|")
        "      #{case_pattern}) subcommand=\"#{subcommand.name}\"; break ;;"
      end.join("\n")
      option_cases = subcommands.map do |subcommand|
        options = command_options(command, subcommand: subcommand.name).keys.sort.join("\n        ")
        <<~EOS
          #{subcommand.name})
                  __brewcomp "
                  #{options}
                  "
                  return
                  ;;
        EOS
      end.join
      named_arg_cases = subcommands.filter_map do |subcommand|
        named_completion_string = generate_bash_named_args_completion(
          Commands.named_args_type(command, subcommand: subcommand.name),
        )
        next if named_completion_string.blank?

        <<~EOS
          #{subcommand.name})#{named_completion_string}
                  ;;
        EOS
      end.join

      <<~COMPLETION
        _brew_#{Commands.method_name command}() {
          local cur="${COMP_WORDS[COMP_CWORD]}"
          local subcommand=""
          local i
          for (( i = 2; i < COMP_CWORD; i++ ))
          do
            case "${COMP_WORDS[i]}" in
        #{subcommand_cases}
              *) ;;
            esac
          done
          case "${cur}" in
            -*)
              case "${subcommand}" in
                "")
                  __brewcomp "
                  #{top_level_options}
                  "
                  return
                  ;;
        #{option_cases.chomp}
                *) ;;
              esac
              ;;
            *) ;;
          esac
          case "${subcommand}" in
            "")
              __brewcomp "#{subcommand_names}"
              ;;
        #{named_arg_cases.chomp}
            *) ;;
          esac
        }
      COMPLETION
    end

    sig { params(command: String, subcommands: T::Array[Homebrew::CLI::Parser::Subcommand]).returns(String) }
    def self.generate_zsh_nested_subcommand_completion(command, subcommands)
      top_level_arguments = generate_zsh_arguments(
        command,
        command_options(command),
        nil,
      ).map { |opt| format_zsh_argument(opt) } + [
        "'1:subcommand:->subcommand'",
        "'*::arg:->args'",
      ]
      subcommand_descriptions = subcommands.flat_map do |subcommand|
        description = subcommand.description
        ([subcommand.name] + subcommand.aliases).map do |subcommand_name|
          if description.present?
            "'#{subcommand_name}:#{format_description(description)}'"
          else
            "'#{subcommand_name}'"
          end
        end
      end.join("\n    ")

      subcommand_cases = subcommands.map do |subcommand|
        names = ([subcommand.name] + subcommand.aliases).join("|")
        options = generate_zsh_arguments(
          command,
          command_options(command, subcommand: subcommand.name),
          Commands.named_args_type(command, subcommand: subcommand.name),
        )
        arguments = options.map! { |opt| format_zsh_argument(opt) }.join(" \\\n          ")
        <<~EOS
          #{names})
                  _arguments \\
                    #{arguments}
                  ;;
        EOS
      end.join

      <<~COMPLETION
        # brew #{command}
        _brew_#{Commands.method_name command}() {
          local state
          local -a subcommands
          subcommands=(
            #{subcommand_descriptions}
          )

          _arguments -C \\
            #{top_level_arguments.join(" \\\n    ")}

          case "$state" in
            subcommand)
              _describe -t subcommands 'subcommand' subcommands
              ;;
            args)
              case "$words[1]" in
        #{subcommand_cases.chomp}
                *) ;;
              esac
              ;;
          esac
        }
      COMPLETION
    end

    sig { params(command: String, subcommands: T::Array[Homebrew::CLI::Parser::Subcommand]).returns(String) }
    def self.generate_fish_nested_subcommand_completion(command, subcommands)
      command_description = format_description Commands.command_description(command, short: true).to_s, fish: true
      lines = if COMPLETIONS_EXCLUSION_LIST.include?(command) ||
                 Commands::HOMEBREW_INTERNAL_COMMAND_ALIASES.key?(command)
        []
      else
        ["__fish_brew_complete_cmd '#{command}' '#{command_description}'"]
      end

      subcommands.each do |subcommand|
        description = subcommand.description
        ([subcommand.name] + subcommand.aliases).each do |subcommand_name|
          line = "__fish_brew_complete_sub_cmd '#{command}' '#{subcommand_name}'"
          line += " '#{format_description(description, fish: true)}'" if description.present?
          lines << line
        end
      end

      lines += command_options(command).sort.filter_map do |opt, desc|
        arg_line = "__fish_brew_complete_arg '#{command}; and [ (count (__fish_brew_args)) = 1 ]' " \
                   "-l #{opt.sub(/^-+/, "")}"
        arg_line += " -d '#{format_description desc, fish: true}'" if desc.present?
        arg_line
      end

      subcommands.each do |subcommand|
        subcommand_names = ([subcommand.name] + subcommand.aliases).join(" ")
        lines += command_options(command, subcommand: subcommand.name).sort.filter_map do |opt, desc|
          arg_line = "__fish_brew_complete_sub_arg '#{command}' '#{subcommand_names}' " \
                     "-l #{opt.sub(/^-+/, "")}"
          arg_line += " -d '#{format_description desc, fish: true}'" if desc.present?
          arg_line
        end
        lines += generate_fish_named_args(
          command,
          Commands.named_args_type(command, subcommand: subcommand.name),
          subcommand: subcommand_names,
        )
      end

      completion_body = lines.join("\n").chomp
      "#{completion_body}\n"
    end
  end
end
