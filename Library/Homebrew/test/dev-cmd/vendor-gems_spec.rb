# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/vendor-gems"

RSpec.describe Homebrew::DevCmd::VendorGems do
  it_behaves_like "parseable arguments"
  it_behaves_like "a documented command", "vendor-gems"

  sig { returns(Homebrew::DevCmd::VendorGems) }
  def vendor_gems_command
    ENV["BUNDLE_GEMFILE"] = (HOMEBREW_LIBRARY_PATH/"Gemfile").to_s
    stub_const("HOMEBREW_LIBRARY_PATH", mktmpdir)
    allow(Gem).to receive(:dir).and_return((HOMEBREW_LIBRARY_PATH/"vendor/bundle").to_s)
    setup_rb = HOMEBREW_LIBRARY_PATH/"vendor/bundle/bundler/setup.rb"
    setup_rb.dirname.mkpath
    setup_rb.write <<~RUBY
      $LOAD_PATH.unshift File.expand_path("\#{__dir__}/../\#{RUBY_ENGINE}/\#{Gem.ruby_api_version}/extensions/#{Gem::Platform.local}/\#{Gem.extension_api_version}/json-3.0.2")
    RUBY

    described_class.new(["--no-commit"]).tap do |command|
      allow(command).to receive(:run_bundle)
      allow(command).to receive(:ohai)
      allow(Utils::GemSetup).to receive(:setup_gem_environment!)
      allow(Utils::GemSetup).to receive(:valid_gem_groups).and_return([])
    end
  end

  it "rejects a stale Bootsnap core gem list" do
    command = vendor_gems_command
    allow(Homebrew::Bootsnap).to receive(:core_gem_names).and_return([])

    expect { command.run }.to raise_error(RuntimeError, /Bootsnap core gem list is out of date/)
  end

  it "accepts reordered Bootsnap core gems" do
    command = vendor_gems_command
    core_gem_names = Homebrew::Bootsnap.core_gem_names.reverse
    allow(Homebrew::Bootsnap).to receive(:core_gem_names).and_return(core_gem_names)

    expect { command.run }.not_to raise_error
  end

  context "with GitHub Actions" do
    sig { returns(Pathname) }
    subject(:extension) { Pathname(Gem::Specification.new.extensions_dir)/"racc" }

    sig { returns(Homebrew::DevCmd::VendorGems) }
    let!(:command) { vendor_gems_command }

    before do
      ENV["GITHUB_ACTIONS"] = "true"
      (extension/"lib").mkpath
      extension.parent.chmod(0777)
      allow(command).to receive(:run_bundle).with("pristine") { FileUtils.remove_entry_secure(extension) }
    end

    it "allows Bundler to securely remove native extensions" do
      expect { command.run }.to change(extension, :exist?).from(true).to(false)
    end
  end

  context "with a different runtime platform" do
    sig { returns(String) }
    subject(:platform) { OS.linux? ? "arm64-darwin-20" : "x86_64-linux" }

    sig { returns(String) }
    let(:load_path) do
      vendor_gems_command.run
      stdout, stderr, status = Open3.capture3(
        *HOMEBREW_RUBY_EXEC_ARGS, "-rrubygems", "-e", <<~RUBY,
          RbConfig::CONFIG["arch"] = ARGV.fetch(1)
          Gem::Platform.local(refresh: true)
          load ARGV.fetch(0)
          puts $LOAD_PATH.first
        RUBY
        HOMEBREW_LIBRARY_PATH/"vendor/bundle/bundler/setup.rb", platform
      )
      raise stderr unless status.success?

      stdout.chomp
    end

    it "uses the runtime platform for native extension load paths" do
      expect(load_path).to eq(
        "#{HOMEBREW_LIBRARY_PATH}/vendor/bundle/#{RUBY_ENGINE}/#{Gem.ruby_api_version}/" \
        "extensions/#{platform}/#{Gem.extension_api_version}/json-3.0.2",
      )
    end
  end
end
