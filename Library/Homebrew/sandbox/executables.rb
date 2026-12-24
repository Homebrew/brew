# typed: strict
# frozen_string_literal: true

class Sandbox
  # Skip Homebrew's own sandbox when it is opted into via
  # `$HOMEBREW_AVOID_NESTED_SANDBOXING` and already running inside another
  # sandbox. The skip is only supported for an unprivileged user in a custom
  # prefix; error out explaining why rather than silently sandboxing (and
  # hanging) when either is not the case.
  sig { returns(T::Boolean) }
  def self.avoid_nested_sandboxing?
    return false unless Homebrew::EnvConfig.avoid_nested_sandboxing?
    return false unless nested_sandbox?

    if Homebrew.default_prefix?
      odie "Refusing to skip the sandbox: `$HOMEBREW_AVOID_NESTED_SANDBOXING` is set " \
           "inside another sandbox but Homebrew is using its default prefix " \
           "(#{HOMEBREW_PREFIX}); this is only supported in a custom prefix."
    end

    if (group = privileged_group)
      odie "Refusing to skip the sandbox: `$HOMEBREW_AVOID_NESTED_SANDBOXING` is set " \
           "inside another sandbox but you are in the privileged `#{group}` " \
           "group; this is only supported for an unprivileged user."
    end

    true
  end

  sig { params(step: String, warn_without_sandbox: T::Boolean).returns(T::Boolean) }
  def self.use_for?(step, warn_without_sandbox: true)
    return false if inherited_sandbox?

    unless available?
      opoo_once "Sandbox unavailable: #{step} without sandboxing." if warn_without_sandbox
      return false
    end

    if avoid_nested_sandboxing?
      opoo_once "#{step.capitalize} without Homebrew's sandbox; relying on the outer sandbox." if warn_without_sandbox
      return false
    end

    true
  end

  sig { void }
  def self.ensure_sandbox_available!
    return if available?

    raise failure_reason || "The sandbox is not available."
  end

  sig { returns(Symbol) }
  def self.state
    available? ? :available : :unavailable
  end

  sig { returns(T.nilable(String)) }
  def self.failure_reason
    return if state == :available

    "The sandbox is not available."
  end

  sig { void }
  def self.reset_state!; end

  sig { params(command: T.any(String, Pathname), writable_path: T.any(String, Pathname), deny_network: T::Boolean).void }
  def self.run_command(*command, writable_path:, deny_network: false)
    ensure_sandbox_available!

    writable_path = Pathname(writable_path).expand_path
    if !writable_path.directory? || !writable_path.writable?
      raise UsageError,
            "`#{writable_path}` is not a writable directory."
    end

    writable_path = writable_path.realpath
    sandbox = new
    sandbox.allow_write_temp_and_cache
    sandbox.allow_write_path writable_path
    sandbox.deny_read_home
    sandbox.deny_all_network if deny_network
    sandbox.run "/bin/sh", "-c", "cd \"$1\" && shift && exec \"$@\"", "brew-sandbox-exec", writable_path, *command
  end

  sig { returns(String) }
  def self.executable_name
    raise NotImplementedError, "Sandbox is not implemented for this OS."
  end

  sig { returns(::PATH) }
  def self.executable_candidate_paths
    executable_path = Pathname.new(executable_name)
    return PATH.new(executable_path.dirname) if executable_path.absolute?

    PATH.new(ORIGINAL_PATHS, ENV.fetch("PATH"), HOMEBREW_BREW_FILE.dirname)
  end

  sig { returns(T.nilable(Pathname)) }
  def self.executable
    executable_candidate_paths.each do |path|
      begin
        candidate = Pathname.new(File.expand_path(executable_name, path))
      rescue ArgumentError
        next
      end

      next if !candidate.file? || !candidate.executable?
      next unless executable_usable?(candidate)

      return candidate
    end

    nil
  end

  sig { returns(Pathname) }
  def self.executable!
    executable || raise("#{executable_name} is required to use the sandbox.")
  end

  sig { params(_candidate: Pathname).returns(T::Boolean) }
  def self.executable_usable?(_candidate)
    true
  end
end
