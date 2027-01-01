# typed: strict

module Ignorable
  include Kernel

  # This is a workaround to enable `raise` to be aliased
  # @see https://github.com/sorbet/sorbet/issues/2378#issuecomment-569474238
  sig { returns(T.noreturn) }
  sig { params(arg0: T.any(T::Class[T.anything], Exception, String)).returns(T.noreturn) }
  sig {
    params(
      arg0: T.any(T::Class[T.anything], Exception),
      arg1: T.anything,
      arg2: T.nilable(T.any(T::Array[String], T::Array[Thread::Backtrace::Location])),
    ).returns(T.noreturn)
  }
  def self.raise(arg0 = nil, arg1 = nil, arg2 = nil); end
end
