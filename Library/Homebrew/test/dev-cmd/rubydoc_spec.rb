# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/rubydoc"

RSpec.describe Homebrew::DevCmd::Rubydoc do
  it_behaves_like "parseable arguments"
  it_behaves_like "a documented command", "rubydoc"

  describe "#run" do
    sig { returns(Pathname) }
    let(:library_path) { mktmpdir }

    before do
      stub_const("HOMEBREW_LIBRARY_PATH", library_path)
      allow(Utils::GemSetup).to receive(:install_bundler_gems!)
      allow(SystemCommand).to receive(:safe_system)
      allow(Utils::Browser).to receive(:open)
    end

    it "installs the documentation gems before generating the documentation with YARD", :aggregate_failures do
      expect(Utils::GemSetup).to receive(:install_bundler_gems!).with(groups: ["doc"]).ordered
      expect(SystemCommand).to receive(:safe_system)
        .with("bundle", "exec", "yard", "doc", "--fail-on-warning", args: ["--output", library_path/"doc"])
        .ordered

      described_class.new([]).run
    end

    it "hides the private and internal APIs when passed --only-public" do
      expect(SystemCommand).to receive(:safe_system).with(
        "bundle", "exec", "yard", "doc", "--fail-on-warning",
        args: ["--hide-api", "private", "--hide-api", "internal", "--output", library_path/"doc"]
      )

      described_class.new(["--only-public"]).run
    end

    it "opens the generated documentation in a browser when passed --open" do
      expect(Utils::Browser).to receive(:open).with("file://#{library_path}/doc/index.html")

      described_class.new(["--open"]).run
    end
  end
end
