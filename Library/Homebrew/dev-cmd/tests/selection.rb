# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Tests
      sig { returns(T::Array[String]) }
      def changed_test_files
        changed_files = Utils::Git.changed_files(HOMEBREW_REPOSITORY)

        odebug "No files have been changed from the default branch." if changed_files.empty?
        return [] if changed_files.empty?

        filestub_regex = %r{Library/Homebrew/([\w/-]+).rb}
        changed_files.filter_map { |file| file[filestub_regex, 1] }
                     .flat_map do |filestub|
          shared_context_tests = case filestub
          when "test/support/helper/spec/shared_context/integration_test",
               "test/support/helper/spec/integration_formulae"
            tests_tagged_with("integration_test")
          when "test/support/helper/spec/shared_context/homebrew_cask"
            tests_tagged_with("cask")
          else
            []
          end
          next shared_context_tests if shared_context_tests.present?

          if filestub.start_with?("test/")
            # Only run tests on *_spec.rb files in test/ folder
            filestub.end_with?("_spec") ? [Pathname("#{filestub}.rb")] : []
          else
            specs_for(filestub)
          end
        end
          .uniq
          .select(&:exist?)
          .map(&:to_s)
      end

      private

      sig { params(filestub: String).returns(T::Array[Pathname]) }
      def specs_for(filestub)
        spec = Pathname("test/#{filestub}_spec.rb")
        return [spec] if spec.exist?

        specs = Pathname.glob("test/#{filestub}/*_spec.rb")
        return specs if specs.present? || filestub.exclude?("/")

        # Split implementations share the specs of the file that loads them.
        parent = File.dirname(filestub)
        parent = parent.delete_prefix("extend/") if parent.start_with?("extend/os/")
        if parent.start_with?("cmd/", "dev-cmd/") && !File.file?("#{parent}.rb")
          parent = parent.tr("_", "-")
        end
        return specs_for(parent) if File.file?("#{parent}.rb")

        [Pathname("test/#{parent}_spec.rb")]
      end

      sig { params(tag: String).returns(T::Array[Pathname]) }
      def tests_tagged_with(tag)
        escaped_tag = Regexp.escape(tag)
        rspec_declaration_methods = %w[describe context it specify example].join("|")
        rspec_declaration_regex = /^\s*(?:RSpec\.)?(?:#{rspec_declaration_methods})\b/
        # Match symbol tag syntax: `:tag_name`.
        symbol_tag_regex = /(?:^|[,(])\s*:#{escaped_tag}\b/
        # Match hash tag syntax: `tag_name: true/false/nil/value`.
        hash_tag_regex = /(?:^|[,(])\s*#{escaped_tag}:\s*(?:true|false|nil|:[a-z_]\w*|[a-z_]\w*)?/i

        Dir.glob("test/**/*_spec.rb").filter_map do |file|
          path = Pathname(file)
          next unless path.exist?

          tagged = path.read.each_line.any? do |line|
            is_rspec_declaration = line.match?(rspec_declaration_regex)
            has_tag = line.match?(symbol_tag_regex) || line.match?(hash_tag_regex)
            is_rspec_declaration && has_tag
          end
          next unless tagged

          path
        end
      end
    end
  end
end
