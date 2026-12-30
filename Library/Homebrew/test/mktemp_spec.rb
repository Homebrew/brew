# typed: strict
# frozen_string_literal: true

require "etc"
require "mktemp"

RSpec.describe Mktemp do
  it "names compact temporary directories" do
    described_class.new("sandbox", compact: true, parent: mktmpdir).run(chdir: false) do |staging|
      directory = staging.tmpdir
      raise "Temporary directory is unexpectedly unset." if directory.nil?

      expect(directory.basename.to_s).to match(/\As-[A-Za-z0-9]{8}\z/)
    end
  end

  it "creates compact temporary directories with mode 0700" do
    described_class.new("sandbox", compact: true, parent: mktmpdir).run(chdir: false) do |staging|
      directory = staging.tmpdir
      raise "Temporary directory is unexpectedly unset." if directory.nil?

      expect(directory.stat.mode & 0777).to eq(0700)
    end
  end

  it "replaces `@` in the prefix with `AT`" do
    described_class.new("python@3.14", parent: mktmpdir).run(chdir: false) do |staging|
      directory = staging.tmpdir
      raise "Temporary directory is unexpectedly unset." if directory.nil?

      expect(directory.basename.to_s).to start_with("pythonAT3.14-")
    end
  end

  it "retries when a compact temporary directory already exists" do
    parent = mktmpdir
    (parent/"s-taken000").mkpath
    allow(SecureRandom).to receive(:alphanumeric).with(8).and_return("taken000", "free0000")

    expect(described_class.new("sandbox", compact: true, parent:).run(chdir: false, &:tmpdir))
      .to eq parent/"s-free0000"
  end

  it "stages retained sources in a fresh cache directory named after the prefix", :aggregate_failures do
    sources = HOMEBREW_CACHE/"Sources/foo"
    (sources/"stale").mkpath

    expect { described_class.new("foo", retain_in_cache: true).run { FileUtils.touch "fresh" } }
      .to output(/Source files for debugging available at:\n#{Regexp.escape(sources.to_s)}\n/).to_stdout
    expect(sources.children).to eq [sources/"fresh"]
  end

  context "when the group of the temporary directory cannot be set" do
    before { allow(File).to receive(:chown).and_raise(Errno::EPERM) }

    it "warns with the name of the group" do
      allow(Etc).to receive(:getgrgid).and_return(Etc::Group.new("brewers"))

      expect { described_class.new("foo").run(chdir: false) { nil } }
        .to output(%r{Failed setting group "brewers" on #{Regexp.escape(HOMEBREW_TEMP.to_s)}/foo-}o).to_stderr
    end

    it "warns with the ID of a group that cannot be looked up" do
      allow(Etc).to receive(:getgrgid).and_raise(ArgumentError)

      expect { described_class.new("foo").run(chdir: false) { nil } }
        .to output(/Failed setting group "\d+" on /).to_stderr
    end
  end

  context "with a directory that cannot be emptied" do
    sig { returns(Pathname) }
    let(:locked) { mktmpdir/"locked" }

    before do
      locked.mkpath
      FileUtils.touch locked/"file"
      locked.chmod 0600
    end

    after { locked.chmod 0700 }

    it "leaves it in place" do
      described_class.new("foo", path: locked.parent).run(chdir: false) { nil }

      expect(locked.parent.children).to eq [locked]
    end
  end
end
