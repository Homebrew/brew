# typed: strict
# frozen_string_literal: true

module OS
  module Linux
    # Helper functions for querying Linux kernel information.
    module Kernel
      sig { returns(Version) }
      def self.minimum_version
        Version.new "3.2"
      end

      sig { returns(T::Boolean) }
      def self.below_minimum_version?
        OS.kernel_version < minimum_version
      end
    end
  end
end
