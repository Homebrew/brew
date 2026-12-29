# typed: strict
# frozen_string_literal: true

module OS
  module Mac
    module Cleanup
      extend T::Helpers

      requires_ancestor { ::Homebrew::Cleanup }

      sig { returns(T::Array[::Pathname]) }
      def system_ruby_candidates
        return [] if !::Homebrew::EnvConfig.developer? || ENV["HOMEBREW_USE_RUBY_FROM_PATH"].blank?

        [which("ruby", ORIGINAL_PATHS)].compact
      end
    end
  end
end

Homebrew::Cleanup.prepend(OS::Mac::Cleanup)
