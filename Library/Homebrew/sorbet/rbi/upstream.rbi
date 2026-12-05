# typed: strict

# This file contains temporary definitions for fixes that have
# been submitted upstream to https://github.com/sorbet/sorbet.

# https://github.com/sorbet/sorbet/pull/11000
module Kernel
  sig {
    params(
      env:     T.any(String, [String, String], T::Hash[String, T.nilable(String)]),
      argv0:   T.any(String, [String, String]),
      args:    String,
      options: T.anything,
    )
      .returns(Integer)
  }
  def spawn(env, argv0 = nil, *args, **options); end
end
