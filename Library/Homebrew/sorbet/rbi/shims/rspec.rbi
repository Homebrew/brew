# typed: strict

module RSpec
  sig { params(block: T.proc.params(config: RSpec::Core::Configuration).void).void }
  def self.configure(&block); end
end

# `:context` hooks receive the example group instance as `example`, not an `Example`.
class RSpec::Core::Configuration
  sig {
    params(
      scope: T.nilable(Symbol),
      meta:  Symbol,
      block: T.proc.bind(RSpec::Core::ExampleGroup).params(example: RSpec::Core::Example).void,
    ).void
  }
  def before(scope = nil, *meta, &block); end

  sig {
    params(
      scope: T.nilable(Symbol),
      meta:  Symbol,
      block: T.proc.bind(RSpec::Core::ExampleGroup).params(example: RSpec::Core::Example).void,
    ).void
  }
  def after(scope = nil, *meta, &block); end

  sig {
    params(
      scope: T.nilable(Symbol),
      meta:  Symbol,
      block: T.proc.bind(RSpec::Core::ExampleGroup).params(example: RSpec::Core::Example::Procsy).void,
    ).void
  }
  def around(scope = nil, *meta, &block); end
end

class RSpec::Core::ExampleGroup
  extend RSpec::Matchers::DSL
  extend Test::Helper::TestEach

  include CopHelper
  include RSpec::SharedContext
  include RSpec::Matchers
  include RSpec::Mocks::ExampleMethods
  include RuboCop::RSpec::ExpectOffense
  include Test::Helper::Cask
  include Test::Helper::Fixtures
  include Test::Helper::Formula
  include Test::Helper::VersionChange
  include Test::Helper::IntegrationTest
  include Test::Helper::MkTmpDir
  include Test::Helper::Subcommand
  include Test::Helper::Dependencies

  # Defined by RuboCop's `:config` shared context.
  sig { returns(RuboCop::Cop::Base) }
  def cop; end
end

module RSpec::Core::MemoizedHelpers
  # The name is RSpec's.
  # rubocop:disable Naming/PredicatePrefix
  sig { returns(RSpec::Expectations::ExpectationTarget) }
  def is_expected; end
  # rubocop:enable Naming/PredicatePrefix
end

module RSpec::Expectations::ExpectationTarget::InstanceMethods
  sig { params(matcher: T.anything, message: T.nilable(T.any(String, Proc)), block: T.nilable(Proc)).void }
  def not_to(matcher = nil, message = nil, &block); end

  sig { params(matcher: T.anything, message: T.nilable(T.any(String, Proc)), block: T.nilable(Proc)).void }
  def to(matcher = nil, message = nil, &block); end
end

module RSpec::Matchers
  sig {
    params(receiver: T.anything, message: T.nilable(Symbol), block: T.nilable(Proc))
      .returns(RSpec::Matchers::BuiltIn::Change)
  }
  def change(receiver = nil, message = nil, &block); end

  sig { params(args: T.anything, block: T.nilable(Proc)).returns(RSpec::Matchers::AliasedNegatedMatcher) }
  def not_to_output(*args, &block); end

  sig { params(expected: T.anything).returns(RSpec::Matchers::BuiltIn::Output) }
  def output(expected = nil); end

  sig {
    params(error: T.anything, message: T.anything, block: T.nilable(Proc))
      .returns(RSpec::Matchers::BuiltIn::RaiseError)
  }
  def raise_error(error = nil, message = nil, &block); end
end

# `method_missing` forwards these to the `output` matcher that `not_to_output` negates.
class RSpec::Matchers::AliasedNegatedMatcher
  sig { returns(T.self_type) }
  def to_stderr; end

  sig { returns(T.self_type) }
  def to_stdout; end
end

class RSpec::Matchers::BuiltIn::Output
  sig { returns(T.self_type) }
  def to_stderr; end

  sig { returns(T.self_type) }
  def to_stdout; end
end

module RSpec::Matchers::Composable
  sig { params(matcher: T.anything).returns(RSpec::Matchers::BuiltIn::Compound::And) }
  def and(matcher); end
end

# RSpec evaluates matcher definitions on the matcher's class and `match` blocks on a matcher instance.
module RSpec::Matchers::DSL
  sig {
    params(
      name:         T.any(String, Symbol),
      declarations: T.proc.bind(T.class_of(RSpec::Matchers::DSL::Matcher)).params(expected: T.untyped).void,
    ).void
  }
  def define(name, &declarations); end

  sig {
    params(
      name:         T.any(String, Symbol),
      declarations: T.proc.bind(T.class_of(RSpec::Matchers::DSL::Matcher)).params(expected: T.untyped).void,
    ).void
  }
  def matcher(name, &declarations); end
end

module RSpec::Matchers::DSL::Macros
  sig {
    params(
      options:     T::Hash[Symbol, T.anything],
      match_block: T.proc.bind(RSpec::Matchers::DSL::Matcher).params(actual: T.untyped).returns(T.anything),
    ).void
  }
  def match(options = {}, &match_block); end
end

class RSpec::Mocks::AllowanceTarget
  sig { params(matcher: RSpec::Mocks::Matchers::Matcher, block: T.nilable(Proc)).void }
  def to(matcher, &block); end
end

class RSpec::Mocks::AnyInstanceAllowanceTarget
  sig { params(matcher: RSpec::Mocks::Matchers::Matcher, block: T.nilable(Proc)).void }
  def to(matcher, &block); end
end

module RSpec::Mocks::ArgumentMatchers
  sig { returns(RSpec::Mocks::ArgumentMatchers::AnyArgsMatcher) }
  def any_args; end

  sig { params(args: T.anything).returns(RSpec::Mocks::ArgumentMatchers::HashIncludingMatcher) }
  def hash_including(*args); end
end

module RSpec::Mocks::ExampleMethods
  sig { params(target: T.anything).returns(RSpec::Mocks::AllowanceTarget) }
  def allow(target); end

  sig { params(klass: T::Module[T.anything]).returns(RSpec::Mocks::AnyInstanceAllowanceTarget) }
  def allow_any_instance_of(klass); end

  sig { params(method_name: T.any(String, Symbol), block: T.nilable(Proc)).returns(RSpec::Mocks::Matchers::Receive) }
  def receive(method_name, &block); end

  sig {
    params(message_return_value_hash: T::Hash[Symbol, T.anything], _block: T.nilable(Proc))
      .returns(RSpec::Mocks::Matchers::ReceiveMessages)
  }
  def receive_messages(message_return_value_hash, &_block); end
end

# The rspec-mocks RBI defines `ExpectHost#expect(target)` with a required
# argument and no block, which conflicts with the block form `expect { ... }`
# required by matchers like `raise_error`, `output`, `change`, etc.
# Override it to match the rspec-expectations signature.
module RSpec::Mocks::ExampleMethods::ExpectHost
  sig { params(value: T.anything, block: T.nilable(T.proc.void)).returns(RSpec::Expectations::ExpectationTarget) }
  def expect(value = nil, &block); end
end

# RSpec defines these dynamically from the methods of `RSpec::Mocks::MessageExpectation`.
class RSpec::Mocks::Matchers::Receive
  sig { params(args: T.anything, kwargs: T.anything, block: T.nilable(Proc)).returns(T.self_type) }
  def and_call_original(*args, **kwargs, &block); end

  sig { params(args: T.anything, kwargs: T.anything, block: T.nilable(Proc)).returns(T.self_type) }
  def and_invoke(*args, **kwargs, &block); end

  sig { params(args: T.anything, kwargs: T.anything, block: T.nilable(Proc)).returns(T.self_type) }
  def and_raise(*args, **kwargs, &block); end

  sig { params(args: T.anything, kwargs: T.anything, block: T.nilable(Proc)).returns(T.self_type) }
  def and_return(*args, **kwargs, &block); end

  sig { params(args: T.anything, kwargs: T.anything, block: T.nilable(Proc)).returns(T.self_type) }
  def and_wrap_original(*args, **kwargs, &block); end

  sig { params(args: T.anything, kwargs: T.anything, block: T.nilable(Proc)).returns(T.self_type) }
  def and_yield(*args, **kwargs, &block); end

  sig { params(args: T.anything, kwargs: T.anything, block: T.nilable(Proc)).returns(T.self_type) }
  def at_least(*args, **kwargs, &block); end

  sig { params(args: T.anything, kwargs: T.anything, block: T.nilable(Proc)).returns(T.self_type) }
  def exactly(*args, **kwargs, &block); end

  sig { params(args: T.anything, kwargs: T.anything, block: T.nilable(Proc)).returns(T.self_type) }
  def once(*args, **kwargs, &block); end

  sig { params(args: T.anything, kwargs: T.anything, block: T.nilable(Proc)).returns(T.self_type) }
  def ordered(*args, **kwargs, &block); end

  sig { params(args: T.anything, kwargs: T.anything, block: T.nilable(Proc)).returns(T.self_type) }
  def times(*args, **kwargs, &block); end

  sig { params(args: T.anything, kwargs: T.anything, block: T.nilable(Proc)).returns(T.self_type) }
  def twice(*args, **kwargs, &block); end

  sig { params(args: T.anything, kwargs: T.anything, block: T.nilable(Proc)).returns(T.self_type) }
  def with(*args, **kwargs, &block); end
end
