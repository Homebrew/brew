# typed: strict
# frozen_string_literal: true

require "rubocops/shared/api_annotation_helper"

RSpec.describe RuboCop::Cop::ApiAnnotationHelper do
  describe "::methods_with_api_level" do
    sig { returns(String) }
    let(:source_path) do
      write_test_file(mktmpdir/"example.rb", <<~RUBY).to_s
        class Example
          # @api public
          sig { returns(String) }
          def name = "example"

          # @api public
          def self.installed?; end

          # @api public
          attr_reader :version

          # @api public
          attr_accessor :tap

          # @api public
          delegate full_name: :tap

          # @api internal
          def reinstall!; end

          # @api public

          def after_blank_line; end

          # @api public
          # one
          # two
          # three
          # four
          # five
          def too_far_away; end

          def unannotated; end
        end
      RUBY
    end

    it "returns the definitions that directly follow an annotation of the given level" do
      expect(described_class.methods_with_api_level(source_path, "public"))
        .to eq(Set["name", "installed?", "version", "tap", "full_name"])
    end

    it "ignores definitions annotated with another level" do
      expect(described_class.methods_with_api_level(source_path, "internal")).to eq(Set["reinstall!"])
    end

    it "returns no methods for a missing source file" do
      expect(described_class.methods_with_api_level((mktmpdir/"missing.rb").to_s, "public")).to be_empty
    end

    it "reads each source file only once per level" do
      annotated_methods = described_class.methods_with_api_level(source_path, "private")
      File.write(source_path, "# @api private\ndef added_later; end\n")

      expect(described_class.methods_with_api_level(source_path, "private")).to eq(annotated_methods)
    end
  end
end
