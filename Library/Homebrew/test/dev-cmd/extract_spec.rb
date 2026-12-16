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

    context "without an explicit version" do
      let(:path) { target[:path]/"Formula/testball@0.2.rb" }

      it "retrieves the most recent formula version", :aggregate_failures, :integration_test do
        expect { brew "extract", "testball", target[:name] }
          .to output(/^#{path}$/).to_stdout.and not_to_output.to_stderr.and be_a_success
        expect(path).to exist
        expect(Formulary.from_path(path).version).to eq "0.2"
        expect(target[:path]/"noop-a.diff").not_to exist
      end
    end

    context "with an explicit version" do
      let(:path) { target[:path]/"Formula/testball@0.1.rb" }

      it "retrieves the specified formula version", :aggregate_failures do
        expect { described_class.new(["testball", target[:name], "--version=0.1"]).run }
          .to output(/^#{path}$/).to_stdout
        expect(path).to exist
        expect(Formulary.from_path(path).version).to eq "0.1"
        expect(target[:path]/"noop-a.diff").to exist
      end
    end

    it "retrieves the compatible version of formula", :aggregate_failures do
      path = target[:path]/"Formula/testball@0.rb"
      expect { described_class.new(["testball", target[:name], "--version=0"]).run }.to output(/^#{path}$/).to_stdout
      expect(path).to exist
      expect(Formulary.from_path(path).version).to eq "0.2"
      expect(target[:path]/"noop-a.diff").not_to exist
    end
  end
end
