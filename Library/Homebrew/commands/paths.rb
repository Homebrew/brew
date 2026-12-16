# typed: strict
# frozen_string_literal: true

module Commands
  # Keep in sync with the command name check in `brew.sh`.
  sig { params(cmd: String).returns(T::Boolean) }
  def self.valid_cmd_name?(cmd)
    cmd.exclude?("/") && %w[. ..].exclude?(cmd)
  end

  sig { params(cmd: String).returns(T::Boolean) }
  def self.valid_internal_cmd?(cmd)
    valid_cmd_name?(cmd) && Utils::Ruby.require?(HOMEBREW_CMD_PATH/cmd)
  end

  sig { params(cmd: String).returns(T::Boolean) }
  def self.valid_internal_dev_cmd?(cmd)
    valid_cmd_name?(cmd) && Utils::Ruby.require?(HOMEBREW_DEV_CMD_PATH/cmd)
  end

  sig { params(cmd: String).returns(T::Boolean) }
  def self.valid_ruby_cmd?(cmd)
    (valid_internal_cmd?(cmd) || valid_internal_dev_cmd?(cmd) || external_ruby_v2_cmd_path(cmd).present?) &&
      (Homebrew::AbstractCommand.command(cmd)&.ruby_cmd? == true)
  end

  sig { params(cmd: String).returns(Symbol) }
  def self.method_name(cmd)
    cmd.to_s
       .tr("-", "_")
       .downcase
       .to_sym
  end

  sig { params(cmd_path: Pathname).returns(Symbol) }
  def self.args_method_name(cmd_path)
    cmd_path_basename = basename_without_extension(cmd_path)
    cmd_method_prefix = method_name(cmd_path_basename)
    :"#{cmd_method_prefix}_args"
  end

  sig { params(cmd: String).returns(T.nilable(Pathname)) }
  def self.internal_cmd_path(cmd)
    return unless valid_cmd_name?(cmd)

    [
      HOMEBREW_CMD_PATH/"#{cmd}.rb",
      HOMEBREW_CMD_PATH/"#{cmd}.sh",
    ].find(&:exist?)
  end

  sig { params(cmd: String).returns(T.nilable(Pathname)) }
  def self.internal_dev_cmd_path(cmd)
    return unless valid_cmd_name?(cmd)

    [
      HOMEBREW_DEV_CMD_PATH/"#{cmd}.rb",
      HOMEBREW_DEV_CMD_PATH/"#{cmd}.sh",
    ].find(&:exist?)
  end

  # Ruby commands which can be `require`d without being run.
  sig { params(cmd: String).returns(T.nilable(Pathname)) }
  def self.external_ruby_v2_cmd_path(cmd)
    return unless valid_cmd_name?(cmd)

    path = which("#{cmd}.rb", tap_cmd_directories)
    require_trusted_command!(path, cmd)
    path if ENV.clear_sensitive_environment! { Utils::Ruby.require?(path) }
  end

  # Ruby commands which are run by being `require`d.
  sig { params(cmd: String).returns(T.nilable(Pathname)) }
  def self.external_ruby_cmd_path(cmd)
    return unless valid_cmd_name?(cmd)

    path = which("brew-#{cmd}.rb", PATH.new(ENV.fetch("PATH")).append(tap_cmd_directories))
    require_trusted_command!(path, cmd)
    path
  end

  sig { params(cmd: String).returns(T.nilable(Pathname)) }
  def self.external_cmd_path(cmd)
    return unless valid_cmd_name?(cmd)

    path = which("brew-#{cmd}", PATH.new(ENV.fetch("PATH")).append(tap_cmd_directories))
    require_trusted_command!(path, cmd)
    path
  end

  sig { params(path: T.nilable(Pathname), cmd: String).void }
  def self.require_trusted_command!(path, cmd)
    return unless path
    return if path.expand_path.ascend.none?(HOMEBREW_TAP_DIRECTORY)

    require "trust"
    Homebrew::Trust.require_trusted_command!(path, cmd)
  end

  sig { params(cmd: String).returns(T.nilable(Pathname)) }
  def self.path(cmd)
    internal_cmd = HOMEBREW_INTERNAL_COMMAND_ALIASES.fetch(cmd, cmd)
    path ||= internal_cmd_path(internal_cmd)
    path ||= internal_dev_cmd_path(internal_cmd)
    path ||= external_ruby_v2_cmd_path(cmd)
    path ||= external_ruby_cmd_path(cmd)
    path ||= external_cmd_path(cmd)
    path
  end
end
