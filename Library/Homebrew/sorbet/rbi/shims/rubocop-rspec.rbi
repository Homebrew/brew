# typed: strict

# https://github.com/Shopify/rbi-central/pull/458

module RuboCop::RSpec::Language
  sig { params(param0: RuboCop::AST::Node).returns(T.nilable(T::Boolean)) }
  def let?(param0 = nil); end

  sig { params(param0: RuboCop::AST::Node).returns(T.nilable(T::Boolean)) }
  def subject?(param0 = nil); end
end
