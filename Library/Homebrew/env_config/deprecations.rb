# typed: strict
# frozen_string_literal: true

module Homebrew
  module EnvConfig
    module_function

    # This tracks process-local warnings, so it must remain mutable.
    WARNED_DEPRECATED_ENVS = T.let(Set.new, T::Set[String]) # rubocop:disable Style/MutableConstant

    sig { void }
    def self.check_deprecated_bash_variables
      force_brew_wrapper
      force_brew_wrapper_help_message
      no_force_brew_wrapper?

      nil
    end

    sig { params(env: T.any(String, Symbol), hash: T::Hash[Symbol, T.untyped]).returns(T.nilable(String)) }
    def env_value(env, hash)
      env = env.to_s
      env_value = ENV.fetch(env, nil)
      return if env_value.nil?

      if env_value.present? && (hash[:default] != true || FALSY_VALUES.exclude?(env_value.downcase))
        odeprecated_env(env, hash)
      end
      if (replacement = hash[:replacement]).is_a?(Symbol)
        ENV[replacement.to_s] ||= env_value
      end
      env_value
    end

    sig { params(env: String, hash: T::Hash[Symbol, T.untyped]).void }
    def odeprecated_env(env, hash)
      return if !hash[:odeprecated] && !hash[:odisabled]
      return unless env_deprecation_applies?(hash)

      replacement = hash[:replacement] if hash.key?(:replacement)
      return if !Homebrew.raise_deprecation_exceptions? && ENV["HOMEBREW_TESTS"].blank? &&
                !WARNED_DEPRECATED_ENVS.add?(env)

      odeprecated env, replacement, disable: hash.fetch(:odisabled, false)
    end

    sig { params(hash: T::Hash[Symbol, T.untyped]).returns(T::Boolean) }
    def env_deprecation_applies?(hash)
      commands = Array(hash[:commands]).map(&:to_s)
      command = ENV.fetch("HOMEBREW_COMMAND", nil)
      return false if commands.present? && command.present? && commands.exclude?(command)

      subcommands = Array(hash[:subcommands]).map(&:to_s)
      subcommand = ENV.fetch("HOMEBREW_SUBCOMMAND", nil)
      return false if subcommands.present? && subcommand.present? && subcommands.exclude?(subcommand)

      true
    end
  end
end
