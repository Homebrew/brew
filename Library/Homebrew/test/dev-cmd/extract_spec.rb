# typed: true
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/extract"

RSpec.describe Homebrew::DevCmd::Extract do
  it_behaves_like "parseable arguments"

  context "when extracting a formula" do
    let!(:target) do
      path = HOMEBREW_TAP_DIRECTORY/"homebrew/homebrew-foo"
      (path/"Formula").mkpath
      target = Tap.fetch("homebrew", "foo")
      core_tap = CoreTap.instance
      core_tap.path.cd do
        system "git", "init"
        # Start with deprecated bottle syntax
        formula_file = Formulary.find_formula_in_tap("testball", core_tap)
        formula_file.dirname.mkpath
        formula_file.write <<~RUBY
          class Testball < Formula
            url "https://brew.sh/testball-0.1.tar.gz"

            bottle do
              cellar :any
            end

            patch do
              file "noop-a.diff"
            end
          end
        RUBY
        FileUtils.cp patch_fixture("noop-a"), "noop-a.diff"
        system "git", "add", "--all"
        system "git", "commit", "-m", "testball 0.1"
        # Replace with a valid formula for the next version
        formula_file.write <<~RUBY
          class Testball < Formula
            url "https://brew.sh/testball-0.2.tar.gz"
          end
        RUBY
        FileUtils.rm "noop-a.diff"
        system "git", "add", "--all"
        system "git", "commit", "-m", "testball 0.2"
      end
      { name: target.name, path: }
    end

    it "retrieves the most recent version of formula", :aggregate_failures, :integration_test do
      path = target[:path]/"Formula/testball@0.2.rb"
      expect { brew "extract", "testball", target[:name] }
        .to output(/^#{path}$/).to_stdout
        .and not_to_output.to_stderr
        .and be_a_success
      expect(path).to exist
      expect(Formulary.from_path(path).version).to eq "0.2"
      expect(target[:path]/"noop-a.diff").not_to exist
    end

    it "retrieves the specified version of formula", :aggregate_failures do
      path = target[:path]/"Formula/testball@0.1.rb"
      expect { described_class.new(["testball", target[:name], "--version=0.1"]).run }
        .to output(/^#{path}$/).to_stdout
      expect(path).to exist
      expect(Formulary.from_path(path).version).to eq "0.1"
      expect(target[:path]/"noop-a.diff").to exist
    end

    it "retrieves the compatible version of formula", :aggregate_failures do
      path = target[:path]/"Formula/testball@0.rb"
      expect { described_class.new(["testball", target[:name], "--version=0"]).run }.to output(/^#{path}$/).to_stdout
      expect(path).to exist
      expect(Formulary.from_path(path).version).to eq "0.2"
      expect(target[:path]/"noop-a.diff").not_to exist
    end

    it "skips revisions where the formula file is empty", :aggregate_failures do
      CoreTap.instance.path.cd do
        Formulary.find_formula_in_tap("testball", CoreTap.instance).write ""
        system "git", "commit", "--quiet", "--all", "-m", "testball emptied"
      end
      path = target[:path]/"Formula/testball@0.1.rb"

      expect { described_class.new(["testball", target[:name], "--version=0.1"]).run }
        .to output(/^#{path}$/).to_stdout
      expect(Formulary.from_path(path).version).to eq "0.1"
    end

    it "fails when no revision has the specified version" do
      expect { described_class.new(["testball", target[:name], "--version=9.9"]).run }
        .to raise_error(SystemExit)
        .and output(/^Error: Could not find testball! The formula or version may not have existed\.$/).to_stderr
        .and output.to_stdout
    end

    it "suggests unshallowing a shallow source tap that lacks the specified version" do
      allow(CoreTap.instance).to receive(:shallow?).and_return(true)

      expect { described_class.new(["testball", target[:name], "--version=9.9"]).run }
        .to raise_error(SystemExit)
        .and output(a_string_ending_with(<<~EOS)).to_stderr.and output.to_stdout
          Error: Could not find testball but homebrew/core is a shallow clone!
          Try again after running:
            git -C "#{CoreTap.instance.path}" fetch --unshallow
        EOS
    end

    context "when the destination formula already exists" do
      let(:path) { target[:path]/"Formula/testball@0.2.rb" }

      before { path.write "existing" }

      it "refuses to overwrite it", :aggregate_failures do
        expect { described_class.new(["testball", target[:name]]).run }
          .to raise_error(SystemExit)
          .and output(a_string_ending_with(<<~EOS)).to_stderr.and output.to_stdout
            Error: Destination formula already exists: #{path}
            To overwrite it and continue anyways, run:
              brew extract --force --version=0.2 testball homebrew/foo
          EOS
        expect(path.read).to eq("existing")
      end

      it "overwrites it with `--force`", :aggregate_failures do
        expect { described_class.new(["--force", "testball", target[:name]]).run }.to output(/^#{path}$/).to_stdout
        expect(path.read).to start_with("class TestballAT02 < Formula")
      end
    end

    context "when a local patch already exists in the destination tap" do
      let(:patch_path) { target[:path]/"noop-a.diff" }

      it "keeps an identical patch" do
        FileUtils.cp patch_fixture("noop-a"), patch_path

        expect { described_class.new(["testball", target[:name], "--version=0.1"]).run }
          .not_to output(/Writing noop-a\.diff/).to_stdout
      end

      it "refuses to overwrite a different patch", :aggregate_failures do
        patch_path.write "different"

        expect { described_class.new(["testball", target[:name], "--version=0.1"]).run }
          .to raise_error(SystemExit)
          .and output(a_string_ending_with(<<~EOS)).to_stderr.and output.to_stdout
            Error: Destination patch already exists: #{patch_path}
            To overwrite it and continue anyways, run:
              brew extract --force --version=0.1 testball homebrew/foo
          EOS
        expect(patch_path.read).to eq("different")
      end

      it "overwrites a different patch with `--force`", :aggregate_failures do
        patch_path.write "different"

        expect { described_class.new(["--force", "testball", target[:name], "--version=0.1"]).run }
          .to output(/Writing noop-a\.diff from revision \h+ to:\n#{patch_path}$/).to_stdout
        expect(patch_path.read).to eq(patch_fixture("noop-a").read)
      end
    end
  end

  context "when extracting a formula from another tap" do
    let(:source_tap) { Tap.fetch("homebrew", "bar") }
    let(:target_tap) { Tap.fetch("homebrew", "foo") }

    before do
      target_tap.path.mkpath
      write_test_file(source_tap.path/"Formula/testball.rb", <<~RUBY)
        class Testball < Formula
          url "https://brew.sh/testball-0.3.tar.gz"
        end
      RUBY
      source_tap.path.cd do
        system "git", "init", "--quiet"
        system "git", "add", "--all"
        system "git", "commit", "--quiet", "-m", "testball 0.3"
      end
    end

    it "finds the formula by its fully-qualified name", :aggregate_failures do
      path = target_tap.path/"Formula/testball@0.3.rb"

      expect { described_class.new(["homebrew/bar/testball", "homebrew/foo"]).run }
        .to output(/^#{path}$/).to_stdout
      expect(Formulary.from_path(path).version).to eq "0.3"
    end
  end

  context "when extracting a cask" do
    let(:source_tap) { CoreCaskTap.instance }
    let(:target_tap) { Tap.fetch("homebrew", "foo") }
    let(:cask_path) { source_tap.new_cask_path("testcask") }

    def write_cask(version, **options)
      write_test_file(options.fetch(:path, cask_path), <<~RUBY)
        cask "testcask" do
          version "#{version}"
          sha256 :no_check

          url "https://brew.sh/testcask-#{version}.zip"
          name "Testcask"
          desc "Test cask"
          homepage "https://brew.sh/"

          app "Testcask.app"
        end
      RUBY
    end

    def commit_all(message, tap: source_tap)
      tap.path.cd do
        system "git", "init", "--quiet"
        system "git", "add", "--all"
        system "git", "commit", "--quiet", "-m", message
      end
    end

    def extract(*args) = described_class.new(["--cask", "testcask", target_tap.name, *args]).run

    before do
      target_tap.path.mkpath
      allow(Utils::GemSetup).to receive(:install_bundler_gems!)
    end

    context "with a local clone of homebrew/cask" do
      before do
        FileUtils.rm_rf source_tap.path
        # Casks were not sharded into subdirectories until 2023.
        old_path = source_tap.cask_dir/"testcask.rb"
        write_cask("0.1,100", path: old_path)
        commit_all("testcask 0.1,100")
        old_path.unlink
        write_cask("0.2")
        commit_all("testcask 0.2")
      end

      it "keeps the token of the most recent version", :aggregate_failures do
        path = target_tap.path/"Casks/testcask.rb"

        expect { extract }.to output(/Searching repository history\n.*^#{path}$/m).to_stdout
        expect(path.read).to eq(cask_path.read)
      end

      it "installs the gems needed to edit the cask", :aggregate_failures do
        expect(Utils::GemSetup).to receive(:install_bundler_gems!).with(groups: ["ast"])

        expect { extract }.to output.to_stdout
      end

      it "removes `deprecate!` and `disable!` stanzas", :aggregate_failures do
        contents = cask_path.read
        cask_path.write contents.sub("  app ", "  disable! date: \"2020-01-01\", because: :discontinued\n\n  app ")
        commit_all("testcask: disable")

        expect { extract }.to output.to_stdout
        expect((target_tap.path/"Casks/testcask.rb").read).to eq(contents)
      end

      it "adds the specified version to the token", :aggregate_failures do
        { "0.1,100" => "testcask@0.1.100", "0.1" => "testcask@0.1" }.each do |version, token|
          path = target_tap.path/"Casks/#{token}.rb"

          expect { extract("--version=#{version}") }.to output(/^#{path}$/).to_stdout
          expect(Cask::CaskLoader.from_path(path)).to have_attributes(token:, version: "0.1,100")
        end
      end

      it "keeps the URL of a cask that uses its token in it", :aggregate_failures do
        cask_path.write cask_path.read.sub("/testcask-", "/\#{token}-")
        commit_all("testcask: use token")

        expect { extract("--version=0.2") }.to output.to_stdout
        expect(Cask::CaskLoader.from_path(target_tap.path/"Casks/testcask@0.2.rb").url.to_s)
          .to eq("https://brew.sh/testcask-0.2.zip")
      end

      it "keeps a version without digits in the token", :aggregate_failures do
        cask_path.write cask_path.read.sub('"0.2"', ":latest")
        commit_all("testcask: use latest")
        path = target_tap.path/"Casks/testcask@latest.rb"

        expect { extract("--version=latest") }.to output(/^#{path}$/).to_stdout
        expect(Cask::CaskLoader.from_path(path)).to have_attributes(token: "testcask@latest", version: "latest")
      end

      it "skips versions that are only for another macOS version", :aggregate_failures do
        contents = cask_path.read
        cask_path.write contents.sub('version "0.2"', <<~RUBY)
          on_big_sur :or_older do
            version "0.2"
          end
          on_monterey :or_newer do
            version "0.3"
          end
        RUBY
        commit_all("testcask 0.3")

        Homebrew::SimulateSystem.with(os: :sequoia) do
          expect { extract("--version=0.2") }.to output.to_stdout
          expect { extract("--version=0.3") }.to output.to_stdout
        end
        expect((target_tap.path/"Casks/testcask@0.2.rb").read).to eq(contents.sub("testcask", "testcask@0.2"))
        expect(target_tap.path/"Casks/testcask@0.3.rb").to exist
      end

      it "finds a cask that has been removed", :aggregate_failures do
        contents = cask_path.read
        cask_path.unlink
        commit_all("Remove testcask")

        expect { extract }.to output.to_stdout
        expect((target_tap.path/"Casks/testcask.rb").read).to eq(contents)
      end

      it "fails when no revision has the specified version" do
        expect { extract("--version=9.9") }
          .to raise_error(SystemExit)
          .and output(/^Error: Could not find testcask! The cask or version may not have existed\.$/).to_stderr
          .and output.to_stdout
      end

      it "skips revisions that are not casks" do
        cask_path.write "class Testcask < Cask\nend\n"
        commit_all("Use the old format")

        expect { extract("--version=0.2") }.to output(%r{/Casks/testcask@0\.2\.rb$}).to_stdout
      end

      it "only overwrites an existing cask with `--force`", :aggregate_failures do
        write_test_file(target_tap.path/"Casks/testcask.rb", "existing")

        expect { extract }
          .to raise_error(SystemExit)
          .and output(a_string_ending_with(<<~EOS)).to_stderr.and output.to_stdout
            Error: Destination cask already exists: #{target_tap.path}/Casks/testcask.rb
            To overwrite it and continue anyways, run:
              brew extract --cask --force testcask homebrew/foo
          EOS
        expect { extract("--force") }.to output.to_stdout
        expect((target_tap.path/"Casks/testcask.rb").read).to eq(cask_path.read)
      end

      it "keeps the version and revision in the suggested command" do
        write_test_file(target_tap.path/"Casks/testcask@0.1.rb", "existing")

        expect { extract("--version=0.1", "--git-revision=HEAD~1") }
          .to raise_error(SystemExit)
          .and output(/^  brew extract --cask --git-revision=HEAD~1 --version=0\.1 --force testcask /).to_stderr
          .and output.to_stdout
      end
    end

    context "without a local clone of homebrew/cask" do
      before { allow(source_tap).to receive(:installed?).and_return(false) }

      it "downloads the most recent version", :aggregate_failures do
        source = mktmpdir/"testcask.rb"
        write_cask("0.3", path: source)
        allow(Homebrew::API::Internal).to receive(:cask_tap_git_head).and_return("abcdef")
        expect(Homebrew::API::Cask).to receive(:source_download_cask).with("testcask")
                                                                     .and_return(Cask::CaskLoader.from_path(source))

        expect { extract }.to output(/from revision abcdef to:/).to_stdout
        expect((target_tap.path/"Casks/testcask.rb").read).to eq(source.read)
      end

      it "needs the clone to find another version" do
        expect { extract("--version=0.1") }.to raise_error(Cask::TapCaskUnavailableError, %r{brew tap homebrew/cask})
      end
    end

    it "finds a cask from another tap by its fully-qualified name" do
      tap = Tap.fetch("homebrew", "bar")
      write_cask("0.4", path: tap.path/"Casks/testcask.rb")
      commit_all("testcask 0.4", tap:)

      expect { described_class.new(["--cask", "homebrew/bar/testcask", target_tap.name]).run }
        .to output(%r{/Casks/testcask\.rb$}).to_stdout
    end
  end
end
