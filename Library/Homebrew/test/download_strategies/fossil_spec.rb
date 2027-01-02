# typed: strict
# frozen_string_literal: true

require "download_strategy"

RSpec.describe FossilDownloadStrategy do
  sig { returns(FossilDownloadStrategy) }
  subject(:strategy) { described_class.new("fossil://https://example.com/repo", "foo", "1.0") }

  sig { params(attributes: T.anything).returns(RSpec::Mocks::InstanceVerifyingDouble) }
  def command_result(**attributes) = instance_double(SystemCommand::Result, **attributes)

  sig { params(args: T.any(String, Pathname)).returns(RSpec::Mocks::Matchers::Receive) }
  def fossil(*args) = receive(:run).with("fossil", hash_including(args:))

  sig { params(stdout: String).void }
  def stub_tip_info(stdout)
    allow(SystemCommand).to fossil("info", "tip", "-R", strategy.cached_location)
      .and_return(command_result(stdout:))
  end

  sig { returns(String) }
  def tip_info
    <<~EOS
      project-name: foo
      hash:         0123456789abcdef 2024-01-02 03:04:05 UTC
      comment:      Initial check-in
    EOS
  end

  describe "#url" do
    it "omits the fossil:// scheme" do
      expect(strategy.url).to eq("https://example.com/repo")
    end
  end

  describe "#cached_location" do
    it "is in a cache directory of its own for the sandbox to write to", :aggregate_failures do
      expect(strategy.cached_location).to eq(HOMEBREW_CACHE/"foo--fossil-sandbox/repository.fossil")
      expect(strategy.sandbox_write_path).to eq(HOMEBREW_CACHE/"foo--fossil-sandbox")
    end
  end

  describe "#source_modified_time" do
    it "returns the time of the latest check-in" do
      stub_tip_info(tip_info)

      expect(strategy.source_modified_time).to eq(Time.utc(2024, 1, 2, 3, 4, 5))
    end

    it "raises an error when the latest check-in cannot be read" do
      stub_tip_info("")

      expect { strategy.source_modified_time }.to raise_error(
        RuntimeError,
        "Could not parse the modification time from `fossil info tip` for #{strategy.cached_location}",
      )
    end
  end

  describe "#last_commit" do
    it "returns the hash of the latest check-in" do
      stub_tip_info(tip_info)

      expect(strategy.last_commit).to eq("0123456789abcdef")
    end

    it "raises an error when the latest check-in cannot be read" do
      stub_tip_info("")

      expect { strategy.last_commit }.to raise_error(
        RuntimeError,
        "Could not parse the commit hash from `fossil info tip` for #{strategy.cached_location}",
      )
    end
  end

  describe "#source_revision" do
    it "reads the hash from the uuid field of older Fossil versions" do
      stub_tip_info("uuid:         fedcba9876543210 2024-01-02 03:04:05 UTC\n")

      expect(strategy.source_revision).to eq("fedcba9876543210")
    end
  end

  describe "#repo_valid?" do
    it "reports whether Fossil can list the repository's branches", :aggregate_failures do
      allow(SystemCommand).to fossil("branch", "-R", strategy.cached_location)
        .and_return(command_result(success?: true), command_result(success?: false))

      expect(strategy.repo_valid?).to be(true)
      expect(strategy.repo_valid?).to be(false)
    end
  end

  describe "#fetch" do
    it "clones the repository into a new cache directory", :aggregate_failures do
      expect(SystemCommand).to fossil("clone", "https://example.com/repo", strategy.cached_location)
        .and_return(command_result)

      expect { strategy.fetch }.to output(%r{Cloning https://example\.com/repo}).to_stdout
      expect(strategy.cached_location.dirname).to be_a_directory
    end

    it "pulls into a valid cached repository", :aggregate_failures do
      strategy.cached_location.dirname.mkpath
      FileUtils.touch strategy.cached_location
      allow(SystemCommand).to fossil("branch", "-R", strategy.cached_location)
        .and_return(command_result(success?: true))

      expect(SystemCommand).to fossil("pull", "-R", strategy.cached_location).and_return(command_result)

      expect { strategy.fetch }.to output(/Updating #{Regexp.escape(strategy.cached_location.to_s)}/).to_stdout
    end

    it "finds Fossil in the fossil formula's bin directory first" do
      opt_bin_path = "#{HOMEBREW_PREFIX}/opt/fossil/bin:#{ENV.fetch("PATH")}"

      expect(SystemCommand).to receive(:run)
        .with("fossil", hash_including(env: { "PATH" => opt_bin_path }))
        .and_return(command_result)

      strategy.quiet!
      strategy.fetch
    end
  end
end
