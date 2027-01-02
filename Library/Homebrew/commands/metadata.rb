# typed: strict
# frozen_string_literal: true

module Commands
  sig { params(command: String, subcommand: T.nilable(String)).returns(T.nilable(T::Array[[String, String]])) }
  def self.command_options(command, subcommand: nil)
    return if command == "help"

    path = self.path(command)
    return unless path

    options_from_path(subcommand, path)
  end

  sig { params(subcommand: T.nilable(String), path: Pathname).returns(T.nilable(T::Array[[String, String]])) }
  private_class_method def self.options_from_path(subcommand, path)
    if (cmd_parser = Homebrew::CLI::Parser.from_cmd_path(path))
      processed_options = if subcommand.nil? && cmd_parser.subcommands.present?
        cmd_parser.processed_options_for_root_command
      else
        cmd_parser.processed_options_for_subcommand(subcommand)
      end
      processed_options.filter_map do |short, long, desc, hidden|
        next if hidden

        option = long || short
        next if option.nil?

        [option, desc]
      end
    else
      options = []
      comment_lines = path.read.lines.grep(/^#:/)
      return options if comment_lines.empty?

      # skip the comment's initial usage summary lines
      comment_lines.slice(2..-1)&.each do |line|
        match_data = / (?<option>-[-\w]+) +(?<desc>.*)$/.match(line)
        options << [match_data[:option], match_data[:desc]] if match_data
      end
      options
    end
  end

  sig { params(command: String, short: T::Boolean).returns(T.nilable(String)) }
  def self.command_description(command, short: false)
    path = self.path(command)
    return unless path

    if (cmd_parser = Homebrew::CLI::Parser.from_cmd_path(path))
      if short
        cmd_parser.description&.split(DESCRIPTION_SPLITTING_PATTERN)&.first
      else
        cmd_parser.description
      end
    else
      comment_lines = path.read.lines.grep(/^#:/)

      # skip the comment's initial usage summary lines
      comment_lines.slice(2..-1)&.each do |line|
        match_data = /^#:  (?<desc>\w.*+)$/.match(line)
        next unless match_data

        desc = match_data[:desc]
        next if desc.nil?

        return desc.split(DESCRIPTION_SPLITTING_PATTERN).first if short

        return desc
      end
      nil
    end
  end

  sig { params(command: String).returns(T::Array[Homebrew::CLI::Parser::Subcommand]) }
  def self.command_subcommands(command)
    path = self.path(command)
    return [] unless path

    cmd_parser = Homebrew::CLI::Parser.from_cmd_path(path)
    return [] if cmd_parser.blank?

    cmd_parser.subcommands
  end

  sig {
    params(command: String, subcommand: T.nilable(String))
      .returns(T.nilable(T.any(T::Array[Symbol], T::Array[String])))
  }
  def self.named_args_type(command, subcommand: nil)
    path = self.path(command)
    return unless path

    cmd_parser = Homebrew::CLI::Parser.from_cmd_path(path)
    return if cmd_parser.blank?

    args_type = if subcommand
      cmd_parser.named_args_type_for_subcommand(subcommand)
    else
      cmd_parser.named_args_type
    end
    Array(args_type)
  end

  # Returns the conflicts of a given `option` for `command`.
  sig { params(command: String, option: String).returns(T.nilable(T::Array[String])) }
  def self.option_conflicts(command, option)
    path = self.path(command)
    return unless path

    cmd_parser = Homebrew::CLI::Parser.from_cmd_path(path)
    return if cmd_parser.blank?

    hidden_options = cmd_parser.processed_options.filter_map do |short, long, _desc, hidden|
      next unless hidden

      option_name = long || short
      next unless option_name

      Homebrew::CLI::Parser.option_to_name(option_name).tr("_", "-")
    end

    cmd_parser.conflicts.map do |set|
      set = set.map { |s| s.tr "_", "-" } - hidden_options
      set - [option] if set.include? option
    end.flatten.compact
  end
end
