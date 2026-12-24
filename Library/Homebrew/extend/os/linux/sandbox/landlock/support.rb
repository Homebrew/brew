# typed: strict
# frozen_string_literal: true

class Sandbox
  class Landlock
    class << self
      # Landlock cannot restrict chmod, chown, extended attributes or timestamp
      # changes. Callers requiring full write isolation must compensate for
      # these limitations:
      # https://www.kernel.org/doc/html/latest/userspace-api/landlock.html#filesystem-flags
      sig { returns(T::Boolean) }
      def full_write_isolation? = false

      sig { returns(T::Boolean) }
      def available?
        state == :available
      end

      sig { returns(Symbol) }
      def state
        @state ||= T.let(compute_state, T.nilable(Symbol))
      end

      sig { returns(T.nilable(Integer)) }
      def abi_version
        state
        @abi_version
      end

      # The Landlock ABI version provided by the running kernel, regardless of
      # whether Homebrew's Linux sandbox is enabled or usable.
      sig { returns(T.nilable(Integer)) }
      def kernel_abi_version
        require "fiddle"

        version = landlock_create_ruleset(nil, 0, CREATE_RULESET_VERSION)
        version if version.positive?
      rescue LoadError, Fiddle::DLError
        nil
      end

      sig { returns(T.nilable(String)) }
      def failure_reason
        case state
        when :available
          nil
        when :config_disabled
          "Landlock cannot be used because Linux sandboxing is disabled."
        when :missing_fiddle
          "Landlock requires Ruby's bundled Fiddle library."
        when :unsupported
          "Landlock is not supported by this Linux kernel."
        when :disabled
          "Landlock is disabled by this Linux kernel."
        when :unsupported_abi
          abi = @abi_version
          if abi
            "Landlock ABI #{MINIMUM_ABI} or later is required; found ABI #{abi}."
          else
            "Landlock ABI #{MINIMUM_ABI} or later is required."
          end
        else
          "Landlock is not available."
        end
      end

      sig { void }
      def reset_state!
        @state = T.let(nil, T.nilable(Symbol))
        @abi_version = T.let(nil, T.nilable(Integer))
      end

      private

      sig { returns(Symbol) }
      def compute_state
        return :config_disabled unless Homebrew::EnvConfig.sandbox_linux?

        begin
          require "fiddle"
        rescue LoadError
          return :missing_fiddle
        end

        version = kernel_abi_version
        if version
          @abi_version = T.let(version, T.nilable(Integer))
          if version >= MINIMUM_ABI
            :available
          else
            :unsupported_abi
          end
        else
          case last_error
          when Errno::ENOSYS::Errno then :unsupported
          when Errno::EOPNOTSUPP::Errno then :disabled
          else                               :unavailable
          end
        end
      end
    end
  end
end
