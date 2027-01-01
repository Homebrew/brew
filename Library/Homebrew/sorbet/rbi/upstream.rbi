# typed: strict

# This file contains temporary definitions for fixes that have
# been submitted upstream to https://github.com/sorbet/sorbet
# or https://github.com/Shopify/rbi-central.

# https://github.com/sorbet/sorbet/pull/11108
class CSV
  sig { params(path: String).returns(T::Array[T::Array[T.nilable(String)]]) }
  sig {
    params(
      path:    String,
      options: T::Hash[Symbol, T.untyped],
    ).returns(T.any(CSV::Table, T::Array[T::Array[T.untyped]]))
  }
  def self.read(path, options = {}); end
end

# https://github.com/sorbet/sorbet/pull/11121
class Dir
  sig {
    params(
      prefix_suffix: T.nilable(T.any(String, T::Array[String])),
      tmpdir:        T.nilable(T.any(Pathname, String)),
    ).returns(String)
  }
  sig {
    type_parameters(:U).params(
      prefix_suffix: T.nilable(T.any(String, T::Array[String])),
      tmpdir:        T.nilable(T.any(Pathname, String)),
      blk:           T.proc.params(dir: String).returns(T.type_parameter(:U)),
    ).returns(T.type_parameter(:U))
  }
  def self.mktmpdir(prefix_suffix = nil, tmpdir = nil, &blk); end
end

# https://github.com/sorbet/sorbet/pull/11121
class Tempfile
  sig {
    params(
      basename: T.any(String, [String, String]),
      tmpdir:   T.nilable(T.any(Pathname, String)),
      mode:     Integer,
      options:  T.untyped,
    ).returns(File)
  }
  sig {
    type_parameters(:T).params(
      basename: T.any(String, [String, String]),
      tmpdir:   T.nilable(T.any(Pathname, String)),
      mode:     Integer,
      options:  T.untyped,
      blk:      T.proc.params(arg0: File).returns(T.type_parameter(:T)),
    ).returns(T.type_parameter(:T))
  }
  def self.create(basename = "", tmpdir = nil, mode: 0, **options, &blk); end

  sig {
    params(
      basename: T.any(String, [String, String]),
      tmpdir:   T.nilable(T.any(Pathname, String)),
      mode:     Integer,
      options:  T.untyped,
    ).void
  }
  def initialize(basename = "", tmpdir = nil, mode: 0, **options); end
end

# Not submitted yet, as Sorbet has no `rbi/stdlib/prism.rbi`.
module Prism
  sig { params(_arg0: T.anything).returns(Prism::ParseResult) }
  def self.parse(*_arg0); end

  sig { params(_arg0: T.anything).returns(T::Boolean) }
  def self.parse_success?(*_arg0); end
end
