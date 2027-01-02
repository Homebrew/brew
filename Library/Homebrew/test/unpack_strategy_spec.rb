# typed: true
# frozen_string_literal: true

RSpec.describe UnpackStrategy do
  describe ".detect" do
    test_each_hash({
      air:    "an `app` or `pkg` Cask artifact",
      bazaar: "UnpackStrategy::Git or a stable archive URL",
      cab:    "UnpackStrategy::GenericUnar",
      lha:    "UnpackStrategy::GenericUnar",
      lzma:   "UnpackStrategy::Xz",
      pax:    "UnpackStrategy::Tar",
      rar:    "UnpackStrategy::GenericUnar",
      sit:    "UnpackStrategy::GenericUnar",
      xar:    "UnpackStrategy::GenericUnar",
    }) do |type, replacement|
      it "deprecates the #{type} strategy" do
        expect { described_class.detect(Pathname("archive"), type:) }
          .to raise_error(MethodDeprecatedError, /#{Regexp.escape(replacement)}/)
      end
    end
  end

  describe ".from_name" do
    it "finds a strategy by its class name" do
      expect(described_class.from_name("UnpackStrategy::Dmg::Mount")).to eq(UnpackStrategy::Dmg::Mount)
    end

    it "raises an error for an unknown strategy name" do
      expect { described_class.from_name("UnpackStrategy::Unknown") }
        .to raise_error(ArgumentError, "Unknown unpack strategy: UnpackStrategy::Unknown")
    end
  end

  describe ".from_type" do
    it "returns nil for an unknown type" do
      expect(described_class.from_type(:unknown)).to be_nil
    end
  end

  describe "#each_directory" do
    it "only yields directories owned by the extracted tree" do
      root = mktmpdir
      (root/"directory").mkpath
      (root/"link").make_symlink(mktmpdir)
      directories = []
      described_class.detect(root).each_directory(root) { |path| directories << path }

      expect(directories).to contain_exactly(root, root/"directory")
    end
  end

  describe "#extract_nestedly" do
    subject(:strategy) { described_class.detect(path) }

    let(:path) { raise "each context must define `path`" }
    let(:unpack_dir) { mktmpdir }

    context "when extracting a GZIP nested in a BZIP2" do
      let(:file_name) { "file" }
      let(:path) do
        dir = mktmpdir

        (dir/"file").write "This file was inside a GZIP inside a BZIP2."
        system "gzip", dir.children.fetch(0).to_s
        system "bzip2", dir.children.fetch(0).to_s

        dir.children.first
      end

      it "can extract nested archives" do
        strategy.extract_nestedly(to: unpack_dir)

        expect(File.read(unpack_dir/file_name)).to eq("This file was inside a GZIP inside a BZIP2.")
      end
    end

    shared_context "when extracting a directory with nested directories" do
      let(:directories) { "A/B/C" }
      let(:executable) { "#{directories}/executable" }
      let(:writable) { true }
      let(:path) do
        (mktmpdir/"file.tar").tap do |path|
          Dir.mktmpdir do |dir|
            dir = Pathname(dir)
            (dir/directories).mkpath
            FileUtils.touch dir/executable
            FileUtils.chmod 0555, dir/executable

            FileUtils.chmod "-w", dir/directories unless writable
            begin
              system "tar", "--create", "--file", path, "--directory", dir.to_s, "A/"
            ensure
              FileUtils.chmod "+w", dir/directories unless writable
            end
          end
        end
      end
    end

    context "when extracting a directory with nested directories" do
      include_context "when extracting a directory with nested directories"

      it "does not recurse into nested directories" do
        strategy.extract_nestedly(to: unpack_dir)
        expect(Pathname.glob(unpack_dir/"**/*")).to include unpack_dir/directories
      end
    end

    context "when extracting a directory with nested directories which are not writable" do
      include_context "when extracting a directory with nested directories"

      let(:writable) { false }

      it "makes them writable but not world-writable", :aggregate_failures do
        strategy.extract_nestedly(to: unpack_dir)

        expect(unpack_dir/directories).to be_writable
        expect(unpack_dir/directories).not_to be_world_writable
      end

      it "does not make other files writable" do
        strategy.extract_nestedly(to: unpack_dir)

        # We don't check `writable?` here as that's always true as root.
        expect((unpack_dir/executable).stat.mode & 0222).to be_zero
      end
    end

    context "when extracting a nested archive" do
      let(:basename) { "file.xyz" }
      let(:path) do
        (mktmpdir/basename).tap do |path|
          mktmpdir do |dir|
            FileUtils.touch dir/"file.txt"
            system "tar", "--create", "--file", path, "--directory", dir.to_s, "file.txt"
          end
        end
      end

      it "does not pass down the basename of the archive" do
        strategy.extract_nestedly(to: unpack_dir, basename:)
        expect(unpack_dir/"file.txt").to be_a_file
      end
    end
  end
end
