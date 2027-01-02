# typed: true
# frozen_string_literal: true

require_relative "shared_examples"

RSpec.describe UnpackStrategy::Tar do
  subject(:path) { TEST_FIXTURE_DIR/"cask/container.tar.gz" }

  include_examples "UnpackStrategy::detect"
  include_examples "#extract", children: ["container"]

  it "only retains xz when tar needs an external decompressor", :every_os do
    ENV["PATH"] = mktmpdir.to_s
    strategy = described_class.new(TEST_FIXTURE_DIR/"cask/container.xz")

    expect(strategy.retained_formula_dependency).to eq(OS.mac? ? nil : "xz")
  end

  it "retains Homebrew's xz when tar falls back to it for LZMA", :every_os do
    bin = Utils::Path.formula_opt_bin("xz")
    write_test_file(bin/"xz", "").chmod 0755
    ENV["PATH"] = bin.to_s

    expect(described_class.new(TEST_FIXTURE_DIR/"cask/container.lzma").retained_formula_dependency)
      .to eq(OS.mac? ? nil : "xz")
  end

  describe "#extract failures" do
    subject(:strategy) { described_class.new(path) }

    let(:unpack_dir) { mktmpdir/"unpacked" }
    let(:disk_space_error) do
      ErrorDuringExecution.new(["tar"], status: 2,
                                        output: [[:stderr, "payload: Write failed: No space left on device\n"]])
    end

    it "reports the archive and destination when tar runs out of disk space" do
      allow(strategy).to receive(:system_command!).and_raise(disk_space_error)

      expect { strategy.extract(to: unpack_dir) }.to raise_error(ExtractionDiskSpaceError, <<~EOS)
        Not enough disk space to extract:
          #{path}
        Free up space on the filesystems containing these directories:
          #{unpack_dir}
          #{strategy.temporary_directory}
        Then try again.
      EOS
    end

    it "preserves tar's original failure as the cause", :aggregate_failures do
      allow(strategy).to receive(:system_command!).and_raise(disk_space_error)

      expect { strategy.extract(to: unpack_dir) }.to raise_error(ExtractionDiskSpaceError) { |error|
        expect(error.cause).to equal(disk_space_error)
      }
    end

    it "handles an out-of-space failure returned by the extraction sandbox" do
      allow(Sandbox).to receive(:isolate_operation?).and_return(true)
      allow(Sandbox).to receive(:operation).and_raise(disk_space_error)

      expect { strategy.extract(to: unpack_dir) }.to raise_error(ExtractionDiskSpaceError)
    end

    it "handles a native out-of-space error" do
      allow(strategy).to receive(:system_command!).and_raise(Errno::ENOSPC)

      expect { strategy.extract(to: unpack_dir) }.to raise_error(ExtractionDiskSpaceError)
    end

    it "does not misreport a corrupt archive as insufficient disk space", :aggregate_failures do
      error = ErrorDuringExecution.new(["tar"], status: 2,
                                                output: [[:stderr, "tar: Unrecognized archive format\n"]])
      allow(strategy).to receive(:system_command!).and_raise(error)

      expect { strategy.extract(to: unpack_dir) }.to raise_error { |raised|
        expect(raised).to equal(error)
      }
    end

    it "uses a UTF-8 locale for tar so non-ASCII paths can be extracted" do
      expect(strategy).to receive(:system_command!).with("tar", hash_including(env: { "LC_ALL" => "en_US.UTF-8" }))

      strategy.extract(to: unpack_dir)
    end
  end

  context "when tar cannot decompress the archive itself" do
    let(:unpack_dir) { mktmpdir }
    let(:commands) { [] }

    before do
      allow(SystemCommand).to receive(:run) do |executable, args:, **|
        commands << [executable, *args.map { |arg| File.basename(arg) }]
        instance_double(SystemCommand::Result)
      end
    end

    it "decompresses an xz archive with unxz before extracting it" do
      allow(DependencyCollector).to receive(:tar_needs_xz_dependency?).and_return(true)

      described_class.new(TEST_FIXTURE_DIR/"cask/container.xz").extract(to: unpack_dir)

      expect(commands).to eq([
        ["unxz", "-q", "-T0", "--", "container.xz"],
        ["tar", "--extract", "--no-same-owner", "--file", "container.xz", "--directory", unpack_dir.basename.to_s],
      ])
    end

    it "decompresses a zstd archive with unzstd before extracting it" do
      described_class.new(TEST_FIXTURE_DIR/"cask/container.tar.zst").extract(to: unpack_dir)

      expect(commands).to eq([
        ["unzstd", "-q", "-T0", "--rm", "--", "container.tar.zst"],
        ["tar", "--extract", "--no-same-owner", "--file", "container.tar.zst", "--directory",
         unpack_dir.basename.to_s],
      ])
    end
  end

  context "with a configured temporary directory" do
    let!(:temporary_directory) { mktmpdir }

    let!(:unpack_dir) { mktmpdir }

    let(:temporary_parents) { [] }

    before do
      strategy = described_class.new(TEST_FIXTURE_DIR/"tarballs/testball-0.1.tbz", temporary_directory:)
      allow(DependencyCollector).to receive(:tar_needs_bzip2_dependency?).and_return(true)

      allow(Dir).to receive(:mktmpdir).and_wrap_original do |original, *args, &block|
        temporary_parents << Pathname(args.fetch(1)) if args.first.to_s.start_with?("homebrew-tar")
        original.call(*args, &block)
      end

      strategy.extract(to: unpack_dir)
    end

    it "keeps decompression intermediates in that directory" do
      expect([temporary_parents, (unpack_dir/"test-0.1/libexec/NOOP").file?, temporary_directory.children])
        .to eq([[temporary_directory], true, []])
    end
  end

  context "when TAR archive is corrupted" do
    subject(:path) do
      (mktmpdir/"test.tar").tap do |path|
        FileUtils.touch path
      end
    end

    include_examples "UnpackStrategy::detect"
  end
end
