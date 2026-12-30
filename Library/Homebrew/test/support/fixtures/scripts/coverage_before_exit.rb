# typed: true
# frozen_string_literal: true

# Runs the script given as the first argument as `$PROGRAM_NAME`. `exec` and
# `exit!` skip `at_exit` handlers, so record the script's coverage before either.
class Object
  private

  def exec(*)
    Homebrew::TestIntegrationCoverage.dump! if defined?(Homebrew::TestIntegrationCoverage)
    super
  end

  def exit!(*)
    Homebrew::TestIntegrationCoverage.dump! if defined?(Homebrew::TestIntegrationCoverage)
    super
  end
end

$PROGRAM_NAME = ARGV.shift
load $PROGRAM_NAME
