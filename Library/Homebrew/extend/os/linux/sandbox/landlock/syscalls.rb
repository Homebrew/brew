# typed: strict
# frozen_string_literal: true

class Sandbox
  class Landlock
    class << self
      sig { params(attributes: T.nilable(String), size: Integer, flags: Integer).returns(Integer) }
      def landlock_create_ruleset(attributes, size, flags)
        @landlock_create_ruleset ||= T.let(
          syscall_function(
            [Fiddle::TYPE_LONG, Fiddle::TYPE_VOIDP, Fiddle::TYPE_SIZE_T, Fiddle::TYPE_UINT],
          ),
          T.nilable(Fiddle::Function),
        )
        @landlock_create_ruleset.call(CREATE_RULESET_SYSCALL, attributes, size, flags)
      end

      sig { params(ruleset_fd: Integer, type: Integer, attributes: String, flags: Integer).returns(Integer) }
      def landlock_add_rule(ruleset_fd, type, attributes, flags)
        @landlock_add_rule ||= T.let(
          syscall_function(
            [Fiddle::TYPE_LONG, Fiddle::TYPE_INT, Fiddle::TYPE_INT, Fiddle::TYPE_VOIDP, Fiddle::TYPE_UINT],
          ),
          T.nilable(Fiddle::Function),
        )
        @landlock_add_rule.call(ADD_RULE_SYSCALL, ruleset_fd, type, attributes, flags)
      end

      sig { params(ruleset_fd: Integer, flags: Integer).returns(Integer) }
      def landlock_restrict_self(ruleset_fd, flags)
        @landlock_restrict_self ||= T.let(
          syscall_function(
            [Fiddle::TYPE_LONG, Fiddle::TYPE_INT, Fiddle::TYPE_UINT],
          ),
          T.nilable(Fiddle::Function),
        )
        @landlock_restrict_self.call(RESTRICT_SELF_SYSCALL, ruleset_fd, flags)
      end

      sig { returns(Integer) }
      def set_no_new_privileges
        @prctl ||= T.let(
          libc_function(
            "prctl",
            [Fiddle::TYPE_INT, Fiddle::TYPE_ULONG, Fiddle::TYPE_ULONG, Fiddle::TYPE_ULONG, Fiddle::TYPE_ULONG],
          ),
          T.nilable(Fiddle::Function),
        )
        @prctl.call(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0)
      end

      sig { params(path: String).returns(Integer) }
      def open_path(path)
        @open ||= T.let(
          libc_function(
            "open",
            [Fiddle::TYPE_CONST_STRING, Fiddle::TYPE_INT],
          ),
          T.nilable(Fiddle::Function),
        )
        @open.call(path, O_PATH | O_CLOEXEC)
      end

      sig { params(file_descriptor: Integer).returns(Integer) }
      def close_file_descriptor(file_descriptor)
        @close ||= T.let(
          libc_function(
            "close",
            [Fiddle::TYPE_INT],
          ),
          T.nilable(Fiddle::Function),
        )
        @close.call(file_descriptor)
      end

      sig { returns(Integer) }
      def last_error
        Fiddle.last_error
      end

      private

      sig { params(arguments: T::Array[Integer]).returns(Fiddle::Function) }
      def syscall_function(arguments)
        libc_function("syscall", arguments, Fiddle::TYPE_LONG)
      end

      sig { params(name: String, arguments: T::Array[Integer], result: Integer).returns(Fiddle::Function) }
      def libc_function(name, arguments, result = Fiddle::TYPE_INT)
        Fiddle::Function.new(Fiddle.dlopen(nil)[name], arguments, result)
      end
    end
  end
end
