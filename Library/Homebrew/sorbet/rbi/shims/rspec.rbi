# typed: strict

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
end

# The rspec-mocks RBI defines `ExpectHost#expect(target)` with a required
# argument and no block, which conflicts with the block form `expect { ... }`
# required by matchers like `raise_error`, `output`, `change`, etc.
# Override it to match the rspec-expectations signature.
module RSpec::Mocks::ExampleMethods::ExpectHost
  sig { params(value: T.untyped, block: T.nilable(T.proc.void)).returns(T.untyped) }
  def expect(value = nil, &block); end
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
      options:     T::Hash[Symbol, T.untyped],
      match_block: T.proc.bind(RSpec::Matchers::DSL::Matcher).params(actual: T.untyped).returns(T.anything),
    ).void
  }
  def match(options = {}, &match_block); end
end
