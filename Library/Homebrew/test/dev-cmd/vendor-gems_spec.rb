# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/vendor-gems"
require "resource"
require "rubygems/package"

RSpec.describe Homebrew::DevCmd::VendorGems do
  it_behaves_like "parseable arguments"
  it_behaves_like "a documented command", "vendor-gems"

  sig { params(args: String).returns(Homebrew::DevCmd::VendorGems) }
  def vendor_gems_command(*args)
    ENV["BUNDLE_GEMFILE"] = (HOMEBREW_LIBRARY_PATH/"Gemfile").to_s
    stub_const("HOMEBREW_LIBRARY_PATH", mktmpdir)
    allow(Gem).to receive(:dir).and_return((HOMEBREW_LIBRARY_PATH/"vendor/bundle").to_s)
    setup_rb = HOMEBREW_LIBRARY_PATH/"vendor/bundle/bundler/setup.rb"
    setup_rb.dirname.mkpath
    setup_rb.write <<~RUBY
      $LOAD_PATH.unshift File.expand_path("\#{__dir__}/../\#{RUBY_ENGINE}/\#{Gem.ruby_api_version}/extensions/#{Gem::Platform.local}/\#{Gem.extension_api_version}/json-3.0.2")
    RUBY

    described_class.new(["--no-commit", *args]).tap do |command|
      allow(command).to receive(:run_bundle)
      allow(command).to receive(:ohai)
      allow(Utils::GemSetup).to receive(:setup_gem_environment!)
      allow(Utils::GemSetup).to receive(:valid_gem_groups).and_return([])
    end
  end

  context "with --non-bundler-gems" do
    sig { returns(Resource) }
    subject(:resource) { Resource.new("mechanize") }

    sig { returns(Homebrew::DevCmd::VendorGems) }
    let!(:command) { vendor_gems_command("--non-bundler-gems") }

    before do
      (HOMEBREW_LIBRARY_PATH/"vendor/gems").mkpath
      (HOMEBREW_LIBRARY_PATH/"Gemfile.lock").write "CHECKSUMS\n  mechanize (1.2.3) sha256=#{"a" * 64}\n"
      allow(Resource).to receive(:new).with("mechanize").and_return(resource)
      allow(resource).to receive(:fetch).and_return(Pathname("mechanize.gem"))
      allow(Gem::Package).to receive(:new).with("mechanize.gem")
                                          .and_return(instance_double(Gem::Package, extract_files: nil))
      allow(SystemCommand).to receive(:safe_system).and_raise("unexpected gem install")
    end

    it "downloads the checksummed mechanize release from the lockfile" do
      command.run
      expect(resource).to have_attributes(url:      "https://rubygems.org/gems/mechanize-1.2.3.gem",
                                          checksum: Checksum.new("a" * 64))
    end

    it "links the unpacked gem" do
      command.run
      expect((HOMEBREW_LIBRARY_PATH/"vendor/gems/mechanize").readlink.to_s).to eq("mechanize-1.2.3/")
    end

    it "refuses to vendor a release without a checksum" do
      (HOMEBREW_LIBRARY_PATH/"Gemfile.lock").write "GEM\n  specs:\n    mechanize (1.2.3)\n"
      expect { command.run }.to raise_error(RuntimeError, /Missing checksum for mechanize/)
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
