# typed: strict

# https://github.com/Shopify/rbi-central/pull/458

class AST::Node
  sig { override.params(other: T.anything).returns(T::Boolean) }
  def ==(other); end

  sig { override.params(indent: Integer).returns(String) }
  def to_s(indent = nil); end
end
