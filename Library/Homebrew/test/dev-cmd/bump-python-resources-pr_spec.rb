# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/bump-python-resources-pr"
require "utils/pypi"

RSpec.describe Homebrew::DevCmd::BumpPythonResourcesPr do
  it_behaves_like "parseable arguments"

  context "with a vulnerable resource" do
    sig { returns(Pathname) }
    let(:formula_path) { mktmpdir/"test.rb" }

    sig { returns(Pathname) }
    def output_path = formula_path.dirname/"result.json"

    sig { returns(String) }
    def old_url = "https://files.pythonhosted.org/packages/vulnerable-1.0.tar.gz"

    sig { returns(String) }
    def new_url = "https://files.pythonhosted.org/packages/vulnerable-1.1.tar.gz"

    sig { returns(String) }
    def original_contents
      <<~RUBY
        class Test < Formula
          url "https://example.com/test-1.0.tar.gz"

          resource "vulnerable" do
            url "#{old_url}"
          end
        end
      RUBY
    end

    sig { params(resource_url: String).returns(Formula) }
    def resource_formula(resource_url)
      formula("test", path: formula_path, tap: CoreTap.instance) do
        T.bind(self, T.class_of(Formula))
        url "https://example.com/test-1.0.tar.gz"
        resource("vulnerable") { url resource_url }
      end
    end

    before do
      formula_path.write(original_contents)
      allow(Utils::GemSetup).to receive(:install_bundler_gems!)
    end

    sig { void }
    def stub_resource_update
      allow(PyPI).to receive(:update_python_resources!) do
        formula_path.write(formula_path.read.sub(old_url, new_url))
      end
      allow(Formulary).to receive(:clear_cache)
      allow(Formulary).to receive(:from_path).with(formula_path).and_return(resource_formula(new_url))
      allow(GitHub).to receive(:check_for_duplicate_pull_requests)
    end

    context "with a dry run" do
      sig { returns(Homebrew::DevCmd::BumpPythonResourcesPr) }
      let(:command) do
        described_class.new([
          "--packages=vulnerable", "--dry-run", "--no-fork", "--output=#{output_path}", "test"
        ])
      end

      before do
        stub_resource_update
        allow(command.args.named).to receive(:to_formulae).and_return([resource_formula(old_url)])
        allow(Homebrew::Bump).to receive(:create_pr)
      end

      it "prepares a pull request without forking" do
        expect(Homebrew::Bump).to receive(:create_pr).with(
          have_attributes({ pr_title: "test: bump python resources", pr_message: include(old_url),
                            commits: have_attributes(first: have_attributes(sourcefile_path: formula_path)) }),
          dry_run: true, no_fork: true,
        )
        command.run
      end

      it "updates the resource and revision before creating the PR", :aggregate_failures do
        expect(Homebrew::Bump).to receive(:create_pr) do
          expect(formula_path.read).to include("revision 1", new_url)
          nil
        end
        command.run
      end

      it "reports the dry run and restores the formula", :aggregate_failures do
        command.run
        expect(JSON.parse(output_path.read))
          .to include("attempted" => true, "updated" => false, "reason" => "Dry run")
        expect(formula_path.read).to eq(original_contents)
      end
    end

    context "with a successful non-dry-run update" do
      before do
        stub_resource_update
        command = described_class.new(["--packages=vulnerable", "--no-fork", "--output=#{output_path}", "test"])
        allow(command.args.named).to receive(:to_formulae).and_return([resource_formula(old_url)])
        allow(Homebrew::Bump).to receive(:create_pr)
          .with(instance_of(Homebrew::Bump::BumpInfo), no_fork: true, dry_run: false)
          .and_return("https://github.com/Homebrew/homebrew-core/pull/123")

        command.run
      end

      it "reports and preserves the update", :aggregate_failures do
        expect(JSON.parse(output_path.read)).to include(
          "attempted" => true,
          "updated"   => true,
          "reason"    => "https://github.com/Homebrew/homebrew-core/pull/123",
        )
        expect(formula_path.read).to include("revision 1", new_url)
      end
    end

    context "when resource updating raises an error" do
      sig { returns(Homebrew::DevCmd::BumpPythonResourcesPr) }
      let(:command) { described_class.new(["--packages=vulnerable", "--output=#{output_path}", "test"]) }

      before do
        allow(command.args.named).to receive(:to_formulae).and_return([resource_formula(old_url)])
        allow(PyPI).to receive(:update_python_resources!) do
          formula_path.write("partially updated")
          raise ArgumentError, "cannot resolve metadata"
        end
      end

      it "restores the formula", :aggregate_failures do
        expect(Homebrew::Bump).not_to receive(:create_pr)

        command.run

        expect(JSON.parse(output_path.read)).to include(
          "attempted" => false,
          "updated"   => false,
          "reason"    => "`update_python_resources!` raised `ArgumentError`: cannot resolve metadata",
        )
        expect(formula_path.read).to eq(original_contents)
      end
    end
  end
end
