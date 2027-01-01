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
