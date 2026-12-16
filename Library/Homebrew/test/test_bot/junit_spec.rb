# typed: strict
# frozen_string_literal: true

require "test_bot"

RSpec.describe Homebrew::TestBot::Junit do
  # Regression test: Junit requires REXML before use. Without the require calls in #initialize,
  # environments that don't load REXML elsewhere (e.g. Linux CI) raise
  # "uninitialized constant Homebrew::TestBot::Junit::REXML".
  describe "#initialize and #build and #write" do
    context "without NameError" do
      sig { returns(Homebrew::TestBot::Junit) }
      subject(:junit) do
        start_time = Time.utc(2024, 1, 15, 12, 0, 0)
        step = instance_double(
          Homebrew::TestBot::Step,
          command_short: "audit",
          status:        :passed,
          time:          1.5,
          start_time:    start_time,
          passed?:       true,
          command:       ["brew", "audit", "foo"],
        )
        test = instance_double(Homebrew::TestBot::Test, steps: [step])

        described_class.new([test])
      end

      sig { returns(String) }
      let(:path) do
        junit.build(filters: ["audit"])

        tmpdir = mktmpdir.to_s
        "#{tmpdir}/junit.xml"
      end

      it "loads REXML and produces valid JUnit XML", :aggregate_failures do
        junit.write(path)

        expect(File).to exist(path)
        expect(File.read(path)).to include("<?xml", "testsuites", "testcase", "name='audit'")
      end
    end

    context "with failed and ignored steps" do
      sig { returns(Homebrew::TestBot::Junit) }
      subject(:junit) do
        start_time = Time.utc(2024, 1, 15, 12, 0, 0)
        steps = [:failed, :ignored].map do |status|
          instance_double(Homebrew::TestBot::Step, command_short: "test", status:, time: 2.0, start_time:,
                          passed?: false, ignored?: status == :ignored, command: %w[brew test foo])
        end
        test = instance_double(Homebrew::TestBot::Test, steps:)

        described_class.new([test])
      end

      sig { returns(String) }
      let(:path) do
        junit.build(filters: ["test"])

        tmpdir = mktmpdir.to_s
        "#{tmpdir}/junit.xml"
      end

      it "reports failures and skips respectively" do
        junit.write(path)

        expect(REXML::XPath.match(REXML::Document.new(File.read(path)), "//testcase/*").map(&:name))
          .to eq(%w[failure skipped])
      end
    end
  end
end
