# typed: strict

module Cask
  module CaskLoader
    sig {
      params(ref: String, config: T.nilable(Config),
             warn: T::Boolean, fallback_to_installed: T::Boolean).returns(Cask)
    }
    def self.load(ref, config: nil, warn: true, fallback_to_installed: false); end

    sig { params(ref: String, warn: T::Boolean).returns(T.any(FromAPILoader, FromTapLoader, NullLoader)) }
    def self.loader_for(ref, warn: true); end
  end
end

# Cask files call `cask` at the top level, where Sorbet can't see the `Cask::CaskLoader` that evaluates them.
# A top-level `def self.cask` would be flagged by `Style/TopLevelMethodDefinition`.
# rubocop:disable Style/ClassMethodsDefinitions
class << self
  sig { params(header_token: String, block: T.nilable(T.proc.bind(Cask::DSL).void)).returns(Cask::Cask) }
  def cask(header_token, &block); end
end
# rubocop:enable Style/ClassMethodsDefinitions
