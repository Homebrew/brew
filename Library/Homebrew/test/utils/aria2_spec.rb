# typed: true
# frozen_string_literal: true

require "utils/aria2"

RSpec.describe Utils::Aria2 do
  subject(:download) { described_class.download?(url, url, to:, size:, checksum:, deadline: nil) }

  let(:url) { "https://example.com/file" }
  let(:to) { mktmpdir/"downloads"/"file.incomplete" }
  let(:checksum) { Checksum.new("a" * 64) }
  let(:size) { 64 * 1024 * 1024 }
  let(:executable) { Pathname("/path/to/aria2c") }

  before do
    allow(Utils::Shell).to receive(:which).with("aria2c", ORIGINAL_PATHS).and_return(executable)
  end

  it "stages and checks the download before moving it to the normal temporary path" do
    allow(SystemCommand).to receive(:run).with(
      executable,
      hash_including(args: array_including("--no-conf", "--no-netrc", "--checksum=sha-256=#{checksum.hexdigest}")),
    ) do |_, args:, **|
      directory = args.find { |argument| argument.start_with?("--dir=") }
      raise "missing aria2 output directory" if directory.nil?

      File.open(File.join(directory.delete_prefix("--dir="), "download"), "wb") { |file| file.truncate(size) }
      instance_double(SystemCommand::Result, success?: true)
    end

    download

    expect(to.size).to eq(size)
  end

  it "removes a failed transfer and its control file" do
    allow(SystemCommand).to receive(:run) do |_, args:, **|
      directory = args.find { |argument| argument.start_with?("--dir=") }
      raise "missing aria2 output directory" if directory.nil?

      FileUtils.touch(File.join(directory.delete_prefix("--dir="), "download.aria2"))
      instance_double(SystemCommand::Result, success?: false)
    end

    download

    expect(to.dirname.children).to be_empty
  end

  context "without aria2c" do
    let(:executable) { nil }

    it { is_expected.to be false }
  end

  context "with an existing curl partial file" do
    before do
      to.dirname.mkpath
      to.write("curl partial")
    end

    it { is_expected.to be false }
  end

  context "with the secure redirect policy enabled" do
    before { ENV["HOMEBREW_NO_INSECURE_REDIRECT"] = "1" }

    it { is_expected.to be false }
  end

  context "with aria2 disabled" do
    before { ENV["HOMEBREW_NO_ARIA2"] = "1" }

    it { is_expected.to be false }
  end
end
