# typed: strict
# frozen_string_literal: true

module OS
  module Linux
    module Cleanup
      extend T::Helpers

      requires_ancestor { Homebrew::Cleanup }

      sig { returns(T::Array[::Pathname]) }
      def system_ruby_candidates
        rubies = [which("ruby"), which("ruby", ORIGINAL_PATHS)].compact
        system_ruby = ::Pathname.new("/usr/bin/ruby")
        rubies << system_ruby if system_ruby.exist?
        rubies
      end
    end
  end
end

Homebrew::Cleanup.prepend(OS::Linux::Cleanup)
