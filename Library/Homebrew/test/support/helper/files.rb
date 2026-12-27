# typed: true
# frozen_string_literal: true

module Test
  module Helper
    module Files
      # Used for both RSpec file paths and brew tests --only=file:line selectors.
      MACOS_SPEC = %r{(?:\A|/)test/os/mac(?:/|_spec\.rb(?:\z|:))}
      LINUX_SPEC = %r{(?:\A|/)test/os/linux(?:/|_spec\.rb(?:\z|:))}

      def self.find_files
        return [] unless File.exist?(TEST_TMPDIR)

        Find.find(TEST_TMPDIR)
            .reject { File.basename(it) == ".DS_Store" }
            .reject { TEST_DIRECTORIES.include?(Pathname(it)) }
            .map { it.sub(TEST_TMPDIR, "") }
      end
    end
  end
end
