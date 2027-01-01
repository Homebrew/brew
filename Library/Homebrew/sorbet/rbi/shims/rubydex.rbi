# typed: strict

# https://github.com/Shopify/rbi-central/pull/458

module Rubydex::Visibility
  sig { returns(T::Boolean) }
  def public?; end
end
