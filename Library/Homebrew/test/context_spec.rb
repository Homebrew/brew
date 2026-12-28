# typed: strict
# frozen_string_literal: true

require "context"

RSpec.describe Context do
  describe "#with_context" do
    it "leaves a thread without its own context following the current context afterwards" do
      verbose_after_block = Thread.new do
        Homebrew.with_context(quiet: true) { nil }
        described_class.current = Context::ContextStruct.new(verbose: true)
        described_class.current.verbose?
      end.value

      expect(verbose_after_block).to be(true)
    end
  end
end
