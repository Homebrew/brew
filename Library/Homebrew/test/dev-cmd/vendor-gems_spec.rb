# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/vendor-gems"

RSpec.describe Homebrew::DevCmd::VendorGems do
  it_behaves_like "parseable arguments"
  it_behaves_like "a documented command", "vendor-gems"

  sig { void }
  def stub_vendor_directory
    ENV["BUNDLE_GEMFILE"] = (HOMEBREW_LIBRARY_PATH/"Gemfile").to_s
    stub_const("HOMEBREW_LIBRARY_PATH", mktmpdir)
    allow(Gem).to receive(:dir).and_return((HOMEBREW_LIBRARY_PATH/"vendor/bundle").to_s)
    setup_rb = HOMEBREW_LIBRARY_PATH/"vendor/bundle/bundler/setup.rb"
    setup_rb.dirname.mkpath
    setup_rb.write <<~RUBY
      $LOAD_PATH.unshift File.expand_path("\#{__dir__}/../\#{RUBY_ENGINE}/\#{Gem.ruby_api_version}/extensions/#{Gem::Platform.local}/\#{Gem.extension_api_version}/json-3.0.2")
    RUBY
    allow(Utils::GemSetup).to receive(:setup_gem_environment!)
    allow(Utils::GemSetup).to receive(:valid_gem_groups).and_return([])
  end

  sig { returns(Homebrew::DevCmd::VendorGems) }
  def vendor_gems_command
    stub_vendor_directory
    described_class.new(["--no-commit"]).tap do |command|
      allow(command).to receive(:run_bundle)
      allow(command).to receive(:ohai)
    end
  end

  # Runs the command with every external command stubbed and returns the commands it would have run.
  sig { params(args: String).returns(T::Array[T::Array[String]]) }
  def vendored_commands(*args)
    stub_vendor_directory
    commands = T.let([], T::Array[T::Array[String]])
    allow(SystemCommand).to receive(:safe_system) { |executable, args:| commands << [executable, *args] }
    allow(Utils::Git).to receive_messages(set_name_email!: nil, setup_gpg!: nil)
    command = described_class.new(args)
    allow(command).to receive(:system) { |*arguments| commands << arguments }
    command.run
    commands
  end

  it "installs, cleans up and commits the vendored gems" do
    expect(vendored_commands).to eq([
      ["bundle", "install", "--standalone", "default"],
      ["bundle", "pristine"],
      ["bundle", "clean"],
      ["git", "add", "Gemfile.lock"],
      ["git", "add", "vendor/bundle"],
      ["git", "commit", "--message", "brew vendor-gems: commit updates."],
    ])
  end

  it "updates the gems passed to --update and stages the lockfile before installing" do
    expect(vendored_commands("--update=json,rack").first(3)).to eq([
      ["bundle", "update", "json", "rack"],
      ["git", "add", "Gemfile.lock"],
      ["bundle", "install", "--standalone", "default"],
    ])
  end

  it "prints each step, with the arguments of `bundle install` only" do
    expect { vendored_commands("--update=json") }.to output(
      /==> bundle update\n==> git add Gemfile.lock\n==> bundle install --standalone default\n==> bundle pristine\n/,
    ).to_stdout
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
