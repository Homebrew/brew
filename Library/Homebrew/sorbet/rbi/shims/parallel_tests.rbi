# typed: strict

module ParallelTests
  sig { params(count: T.nilable(Integer)).returns(Integer) }
  def self.determine_number_of_processes(count); end

  class CLI
    sig { params(argv: T::Array[String]).void }
    def run(argv); end
  end

  module RSpec
    class Runner
      sig {
        params(
          tests:      T::Array[String],
          num_groups: Integer,
          options:    T::Hash[Symbol, String],
        ).returns(T::Array[T::Array[String]])
      }
      def self.tests_in_groups(tests, num_groups, options = {}); end
    end
  end
end
