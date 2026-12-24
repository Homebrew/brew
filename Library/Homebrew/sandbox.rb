# typed: strict
# frozen_string_literal: true

require "etc"
require "io/console"
require "pty"
require "tempfile"
require "system_command"
require "exceptions"
require "mktemp"
require "utils/fork"
require "utils/output"

# Helper class for running a sub-process inside of a sandboxed environment.
class Sandbox
  include Utils::Output::Mixin
  extend Utils::Output::Mixin

  @tty_state = T.let(nil, T.nilable(String))

  # Privileged groups that are expected to be able to use a working sandbox.
  PRIVILEGED_GROUPS = %w[admin staff root wheel].freeze

  # Home-relative credential paths needed by Git downloads.
  GIT_CREDENTIAL_PATHS = %w[.ssh .gitconfig .git-credentials .config/gh .netrc].freeze
  private_constant :GIT_CREDENTIAL_PATHS

  # A read-only descriptor identifies Homebrew's sandbox across exec, without trusting ENV.
  INHERITANCE_FD = 198
  INHERITANCE_FILE = __FILE__
  private_constant :INHERITANCE_FILE

  class SandboxPathFilter
    sig { returns(String) }
    attr_reader :path

    sig { returns(Symbol) }
    attr_reader :type

    sig { params(path: String, type: Symbol).void }
    def initialize(path:, type:)
      @path = T.let(path.freeze, String)
      @type = type
    end
  end
  private_constant :SandboxPathFilter

  class SandboxRule
    sig { returns(T::Boolean) }
    attr_reader :allow

    sig { returns(String) }
    attr_reader :operation

    sig { returns(T.nilable(SandboxPathFilter)) }
    attr_reader :filter

    sig { returns(T.nilable(String)) }
    attr_reader :modifier

    sig {
      params(allow: T::Boolean, operation: String, filter: T.nilable(SandboxPathFilter),
             modifier: T.nilable(String)).void
    }
    def initialize(allow:, operation:, filter:, modifier:)
      @allow = allow
      @operation = operation
      @filter = filter
      @modifier = modifier
    end
  end
  private_constant :SandboxRule

  # Configuration profile for a sandbox.
  class SandboxProfile
    sig { returns(T::Array[SandboxRule]) }
    attr_reader :rules

    sig { void }
    def initialize
      @rules = T.let([], T::Array[SandboxRule])
    end

    sig { params(rule: SandboxRule).void }
    def add_rule(rule)
      @rules << rule
    end
  end
  private_constant :SandboxProfile

  sig { returns(T::Boolean) }
  def self.available?
    false
  end

  sig { returns(T::Boolean) }
  def self.full_write_isolation? = true

  # Whether workers attempt to discard the parent's macOS privacy permissions.
  sig { returns(T::Boolean) }
  def self.disclaims_tcc_responsibility? = false

  # Whether Homebrew is itself running inside another sandbox, which would make
  # its own nested sandbox hang (macOS) or fail to start (Linux). Overridden
  # per-OS.
  sig { returns(T::Boolean) }
  def self.nested_sandbox? = false

  # Groups whose members are refused `$HOMEBREW_AVOID_NESTED_SANDBOXING`. Overridden per-OS.
  sig { returns(T::Array[String]) }
  def self.privileged_groups = PRIVILEGED_GROUPS

  # The group that prevents the current user from relying on an outer sandbox.
  sig { returns(T.nilable(String)) }
  def self.privileged_group
    privileged_groups.find do |name|
      group = Etc.getgrnam(name)
      group && Process.groups.include?(group.gid)
    rescue ArgumentError
      false
    end
  end

  # Only the sandbox launcher passes this descriptor to its child.
  sig { returns(T::Boolean) }
  def self.inherited_sandbox?
    return false unless File.identical?(IO.new(INHERITANCE_FD, autoclose: false), INHERITANCE_FILE)

    # Ordinary file permissions cannot establish sandbox confinement.
    # When they already deny writes, rely on the inherited descriptor instead.
    return true unless File.stat(HOMEBREW_BREW_FILE).writable?

    # Probe without creating, truncating or modifying the executable.
    File.open(HOMEBREW_BREW_FILE, File::WRONLY) do
      raise "Inherited sandbox permits writes to #{HOMEBREW_BREW_FILE}"
    end
  rescue Errno::EBADF
    false
  rescue Errno::EACCES, Errno::EPERM, Errno::EROFS
    true
  end

  sig { void }
  def initialize
    @profile = T.let(SandboxProfile.new, SandboxProfile)
    @failed = T.let(false, T::Boolean)
    @logfile = T.let(nil, T.nilable(T.any(String, Pathname)))
    @start = T.let(nil, T.nilable(Time))
  end

  sig { params(file: T.any(String, Pathname)).void }
  def record_log(file)
    @logfile = file
  end

  sig { returns(SandboxProfile) }
  attr_reader :profile

  private

  sig { returns(T::Boolean) }
  attr_reader :failed

  sig { returns(T.nilable(T.any(String, Pathname))) }
  attr_reader :logfile

  sig { returns(T.nilable(Time)) }
  attr_reader :start
end

require_relative "sandbox/operations"
require_relative "sandbox/executables"
require_relative "sandbox/read_access"
require_relative "sandbox/write_access"
require_relative "sandbox/execution"
require_relative "sandbox/terminal"

require "extend/os/sandbox"
