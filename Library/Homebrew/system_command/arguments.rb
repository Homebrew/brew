# typed: strict
# frozen_string_literal: true

class SystemCommand
  sig { returns(T::Array[String]) }
  def command
    prefix = if sudo?
      unless self.class.sudo_available?
        raise ErrorDuringExecution.new([executable.to_s, *expanded_args], status: 1, secrets: @secrets,
                                       output: [[:stderr, "sudo is unavailable or disabled by HOMEBREW_NO_SUDO.\n"]])
      end

      askpass_flags = ENV.key?("SUDO_ASKPASS") ? ["-A"] : []
      user_flags = []
      if Homebrew::EnvConfig.sudo_through_sudo_user?
        if homebrew_sudo_user.blank?
          raise ArgumentError, "`$HOMEBREW_SUDO_THROUGH_SUDO_USER` set but `$SUDO_USER` unset!"
        end

        # `package/scripts/setup-sudo` matches this nested sudo command in its sudoers policy.
        # Only the final command needs the requested environment.
        user_flags += ["--prompt", "Password for %p:", "-u", homebrew_sudo_user, *askpass_flags,
                       "--", "/usr/bin/sudo", "--prompt=Homebrew password for %p:"]
      end
      user_flags += ["-u", "root"] if @sudo_as_root
      ["/usr/bin/sudo", *user_flags, *askpass_flags, "-E", *env_args, "--"]
    else
      ["/usr/bin/env"]
    end
    [*prefix, executable.to_s, *expanded_args]
  end

  private

  sig { returns(T::Boolean) }
  def sudo? = @sudo

  sig { returns(T::Boolean) }
  def debug?
    return super if @debug.nil?

    @debug
  end

  sig { returns(T::Boolean) }
  def verbose?
    return super if @verbose.nil?

    @verbose
  end

  sig { returns(T::Array[String]) }
  def env_args
    set_variables = env.compact.map do |name, value|
      sanitized_name = Shellwords.escape(name)
      sanitized_value = Shellwords.escape(value)
      "#{sanitized_name}=#{sanitized_value}"
    end

    return [] if set_variables.empty?

    set_variables
  end

  sig { returns(T.nilable(String)) }
  def homebrew_sudo_user
    ENV.fetch("HOMEBREW_SUDO_USER", nil)
  end

  sig { returns(T::Array[String]) }
  def expanded_args
    @expanded_args ||= args.map do |arg|
      if arg.is_a?(Pathname)
        File.absolute_path(arg)
      else
        arg.to_s
      end
    end
  end
end
