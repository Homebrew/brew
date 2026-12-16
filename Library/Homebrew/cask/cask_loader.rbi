# typed: strict

# Cask files call `cask` at the top level, where Sorbet can't see the `Cask::CaskLoader` that evaluates them.
# A top-level `def self.cask` would be flagged by `Style/TopLevelMethodDefinition`.
# rubocop:disable Style/ClassMethodsDefinitions
class << self
  sig { params(header_token: String, block: T.nilable(T.proc.bind(Cask::DSL).void)).returns(Cask::Cask) }
  def cask(header_token, &block); end
end
# rubocop:enable Style/ClassMethodsDefinitions
