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

    it "replaces the destination with a cached archive whose checksum matches", :aggregate_failures do
      FileUtils.cp TEST_FIXTURE_DIR/"cask/caffeine.zip", cached_download
      command.run

      expect(unpack_dir/"local-caffeine-1.2.3/Caffeine.app").to be_a_directory
      expect(existing_file).not_to exist
    end
  end

  context "with a cached formula archive" do
    sig { returns(Formula) }
    let(:testball) do
      tarball = TEST_FIXTURE_DIR/"tarballs/testball-0.1.tbz"
      formula("testball") do
        T.bind(self, T.class_of(Formula))
        url "file://#{tarball}"
        sha256 tarball.sha256
      end
    end

    sig { params(args: String).returns(Homebrew::DevCmd::Unpack) }
    def unpack_command(*args)
      described_class.new(["testball", *args]).tap do |command|
        allow(command.args.named).to receive(:to_formulae_and_casks).and_return([testball])
      end
    end

    sig { returns(Pathname) }
    def existing_file = unpack_dir/"testball-0.1/existing.txt"

    before do
      testball.cached_download.dirname.mkpath
      FileUtils.cp TEST_FIXTURE_DIR/"tarballs/testball-0.1.tbz", testball.cached_download
    end

    it "unpacks into the current directory by default" do
      unpack_dir.cd { unpack_command.run }

      expect(unpack_dir/"testball-0.1/main.c").to be_a_file
    end

    it "treats the named arguments as formulae when passed --formula" do
      command = unpack_command("--formula", "--destdir=#{unpack_dir}")
      expect(command.args.named).to receive(:to_formulae_and_casks).with(only: :formula).and_return([testball])

      command.run
    end

    it "refuses to overwrite an existing destination" do
      write_test_file(existing_file, "existing contents")

      expect { unpack_command("--destdir=#{unpack_dir}").run }
        .to raise_error(SystemExit)
        .and output(%r{Destination .*/testball-0\.1 already exists!}).to_stderr
    end

    it "replaces an existing destination when passed --force" do
      write_test_file(existing_file, "existing contents")

      expect { unpack_command("--force", "--destdir=#{unpack_dir}").run }
        .to change(existing_file, :exist?).from(true).to(false)
    end

    it "commits the unpacked source to a new Git repository when passed --git" do
      # Building a formula drops `GIT_AUTHOR_*` from the environment, as "auth" may be sensitive.
      ENV["GIT_CONFIG_GLOBAL"] =
        write_test_file(mktmpdir/"gitconfig", "[user]\nname = Test\nemail = a@example.test\n").to_s
      unpack_command("--git", "--destdir=#{unpack_dir}").run

      expect(Utils.popen_read("git", "-C", (unpack_dir/"testball-0.1").to_s, "log", "--format=%s"))
        .to eq("brew-unpack\n")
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
