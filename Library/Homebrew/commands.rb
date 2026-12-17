# typed: strict
# frozen_string_literal: true

require "command_constants"
require "utils/ruby"

require "utils/text"

require "homebrew"
require "cli/parser"
require "extend/ENV/sensitive"
require "commands/metadata"
require "commands/paths"

# Helper functions for commands.
module Commands
  # This pattern is used to split descriptions at full stops. We only consider a
  # dot as a full stop if it is either followed by a whitespace or at the end of
  # the description. In this way we can prevent cutting off a sentence in the
  # middle due to dots in URLs or paths.
  DESCRIPTION_SPLITTING_PATTERN = /\.(?>\s|$)/

  sig { params(external: T::Boolean, aliases: T::Boolean).returns(T::Array[String]) }
  def self.commands(external: true, aliases: false)
    cmds = internal_commands
    cmds += internal_developer_commands
    cmds += external_commands if external
    cmds += internal_commands_aliases if aliases
    cmds.sort
  end

  sig { params(cmd: String).returns(String) }
  def self.suggestion_message(cmd)
    require "did_you_mean"

    suggestions = DidYouMean::SpellChecker.new(dictionary: commands(external: false, aliases: true)).correct(cmd)
    suggestions = DidYouMean::SpellChecker.new(dictionary: commands(aliases: true)).correct(cmd) if suggestions.empty?
    return "" if suggestions.empty?

    "\nDid you mean #{Utils::Text.to_sentence(suggestions, conjunction: "or")}?"
  end

  # An array of all tap cmd directory {Pathname}s.
  sig { returns(T::Array[Pathname]) }
  def self.tap_cmd_directories
    Pathname.glob HOMEBREW_TAP_DIRECTORY/"*/*/cmd"
  end

  sig { returns(T::Array[Pathname]) }
  def self.internal_commands_paths
    find_commands HOMEBREW_CMD_PATH
  end

  sig { returns(T::Array[Pathname]) }
  def self.internal_developer_commands_paths
    find_commands HOMEBREW_DEV_CMD_PATH
  end

  sig { returns(T::Array[String]) }
  def self.internal_commands
    find_internal_commands(HOMEBREW_CMD_PATH).map(&:to_s)
  end

  sig { returns(T::Array[String]) }
  def self.internal_developer_commands
    find_internal_commands(HOMEBREW_DEV_CMD_PATH).map(&:to_s)
  end

  sig { returns(T::Array[String]) }
  def self.internal_commands_aliases
    HOMEBREW_INTERNAL_COMMAND_ALIASES.keys
  end

  sig { params(path: Pathname).returns(T::Array[String]) }
  def self.find_internal_commands(path)
    raise ArgumentError, "#{path} is not an official command path" \
      unless [HOMEBREW_CMD_PATH, HOMEBREW_DEV_CMD_PATH].include?(path)

    find_commands(path).map(&:basename)
                       .map { |basename| basename_without_extension(basename) }
                       .uniq
                       .reject do |name|
                         # Check the source for `hide_from_man_page!` rather than requiring
                         # every command to build its parser.
                         cmd_path = path/"#{name}.rb"
                         cmd_path.exist? && cmd_path.read.include?("hide_from_man_page!")
                       end
  end

  sig { returns(T::Array[String]) }
  def self.external_commands
    tap_cmd_directories.flat_map do |path|
      commands = find_commands(path).select(&:executable?)
      if path.expand_path.ascend.any?(HOMEBREW_TAP_DIRECTORY)
        require "trust"
        commands = Homebrew::Trust.trusted_command_files(commands)
      end
      commands
        .map { |basename| basename_without_extension(basename) }
        .map { |p| p.to_s.delete_prefix("brew-").strip }
    end.map(&:to_s)
       .sort
  end

  sig { params(path: Pathname).returns(String) }
  def self.basename_without_extension(path)
    path.basename(path.extname).to_s
  end

  sig { params(path: Pathname).returns(T::Array[Pathname]) }
  def self.find_commands(path)
    Pathname.glob("#{path}/*")
            .select(&:file?)
            .sort
  end

  sig { void }
  def self.rebuild_internal_commands_completion_list
    require "completions"

    cmds = internal_commands + internal_developer_commands
    cmds.reject! do |cmd|
      Homebrew::Completions::COMPLETIONS_EXCLUSION_LIST.include?(cmd) ||
        Homebrew::Completions.command_hidden_from_manpage?(cmd)
    end

    file = HOMEBREW_REPOSITORY/"completions/internal_commands_list.txt"
    file.atomic_write("#{cmds.sort.join("\n")}\n")
  end

  sig { void }
  def self.rebuild_commands_completion_list
    require "completions"

    # Ensure that the cache exists so we can build the commands list
    HOMEBREW_CACHE.mkpath

    # Don't reject `command_hidden_from_manpage?` commands here: internal ones
    # are already excluded and checking externals loads every tap command file.
    cmds = commands - Homebrew::Completions::COMPLETIONS_EXCLUSION_LIST

    all_commands_file = HOMEBREW_CACHE/"all_commands_list.txt"
    external_commands_file = HOMEBREW_CACHE/"external_commands_list.txt"
    all_commands_file.atomic_write("#{cmds.sort.join("\n")}\n")
    external_commands_file.atomic_write("#{external_commands.sort.join("\n")}\n")
  end
end
