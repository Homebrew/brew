# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/unpack"

RSpec.describe Homebrew::DevCmd::Unpack do
  sig { returns(Pathname) }
  let(:unpack_dir) { mktmpdir }

  it_behaves_like "parseable arguments"

  context "with a cached Cask archive", :cask do
    sig { returns(Pathname) }
    subject(:cached_download) { Cask::Download.new(Cask::CaskLoader.load("local-caffeine")).cached_download }

    sig { returns(Homebrew::DevCmd::Unpack) }
    let(:command) { described_class.new(["--cask", "local-caffeine", "--force", "--destdir=#{unpack_dir}"]) }

    sig { returns(Pathname) }
    def existing_file = unpack_dir/"local-caffeine-1.2.3/existing.txt"

    before do
      cached_download.dirname.mkpath
      write_test_file(existing_file, "existing contents")
    end

    test_each [".zip", ".tar.gz"] do |extension|
      it "preserves the destination when a cached #{extension} checksum does not match" do
        FileUtils.cp TEST_FIXTURE_DIR/"cask/container.tar.gz", cached_download.sub_ext(extension)
        aggregate_failures do
          expect { command.run }.to raise_error(ChecksumMismatchError)
          expect(existing_file.read).to eq("existing contents")
        end
      end
    end
  end

  context "with unpack destinations" do
    sig { returns(Pathname) }
    subject(:cask_path) { mktmpdir }

    sig { returns(Pathname) }
    let(:path) { mktmpdir }

    it "unpacks a given Formula and Cask archive", :aggregate_failures, :cask, :integration_test do
      setup_test_formula "testball"
      expect { brew "unpack", "testball", "--destdir=#{path}" }.to be_a_success

      expect(path/"testball-0.1").to be_a_directory
      expect { brew "unpack", "--cask", "local-caffeine", "--destdir=#{cask_path}" }.to be_a_success

      expect(cask_path/"local-caffeine-1.2.3").to be_a_directory
    end
  end
end
