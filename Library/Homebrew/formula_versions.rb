# typed: strict
# frozen_string_literal: true

require "formula"
require "utils/output"

# Helper class for traversing a formula's previous versions.
#
# @api internal
class FormulaVersions
  include Context
  include Utils::Output::Mixin

  IGNORED_EXCEPTIONS = [
    ArgumentError, NameError, SyntaxError, TypeError, LegacyDSLError,
    FormulaSpecificationError, FormulaValidationError,
    ErrorDuringExecution, LoadError, MethodDeprecatedError
  ].freeze

  # With `simulated_target`, historical `MacOS` queries answer only from
  # {Homebrew::SimulateSystem}'s target.
  sig {
    params(formula: T.any(Formula, Pathname), simulated_target: T::Boolean, repository: T.nilable(Pathname)).void
  }
  def initialize(formula, simulated_target: false, repository: nil)
    @simulated_target = simulated_target
    name = if formula.is_a?(Formula)
      formula.name
    else
      formula.basename(".rb").to_s
    end
    @name = T.let(name, String)
    resolved_path = formula.is_a?(Formula) ? formula.tap_path : formula
    @path = T.let(resolved_path, Pathname)
    resolved_repository = repository || (formula.tap!.path if formula.is_a?(Formula)) ||
                          raise(ArgumentError, "A repository is required for a historical formula path")
    @repository = T.let(resolved_repository, Pathname)
    relative_path = @path.relative_path_from(@repository).to_s
    @relative_path = T.let(relative_path, String)
    # Also look at e.g. older homebrew-core paths before sharding.
    if (match = @relative_path.match(%r{^(HomebrewFormula|Formula)/(?:[a-z]|lib)/(.+)}))
      old_relative_path = "#{match[1]}/#{match[2]}"
      @old_relative_path = T.let(old_relative_path, T.nilable(String))
    end
    @formula_at_revision = T.let({}, T::Hash[String, Formula])
    @load_error = T.let(nil, T.nilable(Exception))
  end

  # The original error from the most recent failed historical load.
  sig { returns(T.nilable(Exception)) }
  attr_reader :load_error

  private

  sig { returns(String) }
  attr_reader :name, :relative_path

  sig { returns(T.nilable(String)) }
  attr_reader :old_relative_path

  sig { returns(Pathname) }
  attr_reader :path, :repository
end

require_relative "formula_versions/legacy"
require_relative "formula_versions/revisions"
