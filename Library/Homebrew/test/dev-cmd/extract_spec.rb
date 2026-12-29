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
end
