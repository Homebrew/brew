# typed: strict
# frozen_string_literal: true

require "dev-cmd/tests"
# Before an example clears the operating system that this process simulates.
require "extend/os/dev-cmd/tests"

RSpec.describe Homebrew::DevCmd::Tests do
  sig { returns(Homebrew::DevCmd::Tests) }
  subject(:tests) { described_class.new(["--no-parallel", "--only=os/mac/xcode,sandbox/terminal,warnings"]) }

  before do
    %w[CI HOMEBREW_TEST_SIMULATED_OS].each { ENV.delete(it) }
    allow(Utils::GemSetup).to receive_messages(valid_gem_groups: [], install_bundler_gems!: nil)
    allow(tests).to receive_messages(setup_environment!: nil, check_test_environment!: nil)
  end

  describe "#run" do
    it "runs the tests for macOS and a generic OS separately by simulating them" do
      runs = T.let([], T::Array[[T.nilable(String), T.nilable(String)]])
      allow(tests).to receive(:system) do |*arguments|
        runs << [ENV.fetch("HOMEBREW_TEST_SIMULATED_OS", nil), arguments.last]
        system "true"
      end

      tests.run

      expect(runs).to eq([[nil, "test/warnings_spec.rb"], ["macos", "test/os/mac/xcode_spec.rb"],
                          ["generic_os", "test/sandbox/terminal_spec.rb"]])
    end
  end
end
