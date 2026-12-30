# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/install-bundler-gems"

RSpec.describe Homebrew::DevCmd::InstallBundlerGems do
  it_behaves_like "parseable arguments"
  it_behaves_like "a documented command", "install-bundler-gems"

  describe "#run" do
    before { allow(Utils::GemSetup).to receive(:valid_gem_groups).and_return(["audit", "style"]) }

    it "installs the last used groups by default", :aggregate_failures do
      expect(Utils::GemSetup).not_to receive(:forget_user_gem_groups!)
      expect(Utils::GemSetup).to receive(:install_bundler_gems!).with(groups: [])

      described_class.new([]).run
    end

    it "replaces the installed groups with `--groups`", :aggregate_failures do
      expect(Utils::GemSetup).to receive(:forget_user_gem_groups!).ordered
      expect(Utils::GemSetup).to receive(:install_bundler_gems!).with(groups: ["style"]).ordered

      described_class.new(["--groups=style"]).run
    end

    it "keeps the installed groups with `--add-groups`", :aggregate_failures do
      expect(Utils::GemSetup).not_to receive(:forget_user_gem_groups!)
      expect(Utils::GemSetup).to receive(:install_bundler_gems!).with(groups: ["style"])

      described_class.new(["--add-groups=style"]).run
    end

    it "expands `all` to every valid group", :aggregate_failures do
      expect(Utils::GemSetup).not_to receive(:forget_user_gem_groups!)
      expect(Utils::GemSetup).to receive(:install_bundler_gems!).with(groups: ["audit", "style"])

      described_class.new(["--groups=all"]).run
    end
  end

  it "resets Bootsnap after cleaning gems" do
    bundle = "/tmp/bundle"
    allow(Utils::GemSetup).to receive(:setup_gem_environment!)
    allow(Utils::GemSetup).to receive_messages(valid_gem_groups: [], user_gem_groups: [], user_vendor_version: 9)
    allow(Utils::GemSetup).to receive(:find_in_path).with("bundle").and_return("/tmp")
    allow(IO).to receive(:popen).with([bundle, "check"], err: [:child, :out]).and_return("")
    allow(Utils::GemSetup).to receive(:system).with(bundle, "clean", out: :err).and_return(true)
    allow(Utils::GemSetup).to receive(:write_user_gem_groups)
    expect(Homebrew::Bootsnap).to receive(:reset!)

    Kernel.system("true")
    with_env(HOMEBREW_TESTS: nil) { Utils::GemSetup.install_bundler_gems! }
  end
end
