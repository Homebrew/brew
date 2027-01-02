# typed: strict
# frozen_string_literal: true

require "test/support/helper/integration_coverage"

RSpec.describe Homebrew::TestIntegrationCoverage do
  context "with an integration command that calls exec" do
    sig { returns(Process::Status) }
    subject(:status) do
      env = {
        "HOMEBREW_INTEGRATION_COVERAGE_DIR" => directory.to_s,
        "HOMEBREW_INTEGRATION_TEST"         => "integration-command",
        "HOMEBREW_TESTS_COVERAGE"           => "1",
      }
      coverage_helper = HOMEBREW_LIBRARY_PATH/"test/support/helper/integration_coverage"
      script = "abort if defined?(SimpleCov); Object.new.extend(Homebrew).exec('/usr/bin/true')"
      _, _, status = Open3.capture3(
        env,
        *HOMEBREW_RUBY_EXEC_ARGS,
        "-r#{coverage_helper}",
        "-r#{integration_mocks}",
        "-e", script
      )
      status
    end

    sig { returns(Pathname) }
    let(:directory) { mktmpdir }

    sig { returns(Pathname) }
    def integration_mocks = HOMEBREW_LIBRARY_PATH/"test/support/helper/integration_mocks"

    it "records coverage before exec" do
      success = status.success?
      result_path = directory/"integration-command.json"
      coverage = result_path.exist? ? JSON.parse(result_path.read) : {}
      expect([success, coverage.key?(integration_mocks.sub_ext(".rb").to_s)]).to eq([true, true])
    end
  end

  context "with a forked child that calls exec" do
    sig { returns(String) }
    let(:source) { (HOMEBREW_LIBRARY_PATH/"test/support/helper/integration_mocks.rb").to_s }

    sig { params(metadata: T::Hash[Symbol, T::Boolean]).returns(T::Array[Integer]) }
    def recorded_branches(metadata)
      directory = mktmpdir
      script = <<~RUBY
        RSpec = Struct.new(:current_example).new(Struct.new(:metadata).new(#{metadata}))
        Coverage.start(lines: true, branches: true)
        Homebrew::TestIntegrationCoverage.record_forked_children!(ARGV.fetch(0))
        load ARGV.fetch(1)
        Process.wait(fork { Homebrew::Diagnostic::Checks.new.check_integration_test; exec("/usr/bin/true") })
      RUBY
      helper = HOMEBREW_LIBRARY_PATH/"test/support/helper/integration_coverage"
      Open3.capture3(*HOMEBREW_RUBY_EXEC_ARGS, "-r#{helper}", "-e", script, directory.to_s, source)
      directory.glob("fork.*.json").flat_map do |path|
        JSON.parse(path.read).fetch(source).fetch("branches").values.flat_map(&:values)
      end
    end

    it "records the branches that the child of a tagged example ran" do
      expect(recorded_branches({ fork_coverage: true })).to include(1)
    end

    it "does not record the child of any other example" do
      expect(recorded_branches({})).to be_empty
    end
  end

  context "with multiple child results" do
    sig { returns(T::Array[SimpleCov::Result]) }
    subject(:stored_results) { [] }

    sig { returns(Pathname) }
    let(:directory) { mktmpdir }

    sig { returns(String) }
    def source = (HOMEBREW_LIBRARY_PATH/"brew.rb").to_s

    before do
      require "simplecov"
      branches = {
        [:if, 0, 1, 0, 1, 1] => {
          [:then, 1, 1, 0, 1, 1] => 1,
        },
      }
      File.write(directory/"one.json", JSON.generate(source => { lines: [1], branches: }))
      File.write(directory/"two.json", JSON.generate(source => { lines: [2], branches: }))
    end

    it "merges coverage before storing it with SimpleCov" do
      allow(SimpleCov::ResultMerger).to receive(:store_result) { |result| stored_results << result }
      described_class.store_results!(directory)
      stored_result = stored_results.fetch(0)
      coverage = stored_result.original_result.fetch(source)
      expect([coverage.fetch("lines"), coverage.fetch("branches").values.first.values]).to eq([[3], [2]])
    end
  end
end
