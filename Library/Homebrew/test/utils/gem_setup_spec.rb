# typed: strict
# frozen_string_literal: true

require "utils/gem_setup"

RSpec.describe Utils::GemSetup do
  describe "::valid_gem_groups" do
    it "loads Bundler through the RubyGems require hook" do
      expect(described_class).to receive(:require).with("bundler").and_call_original

      described_class.valid_gem_groups
    end
  end

  describe "bundler load paths" do
    sig { returns([String, String]) }
    let(:missing_and_installed_paths) { [(mktmpdir/"missing").to_s, mktmpdir.to_s] }

    around do |example|
      load_path = $LOAD_PATH.dup
      example.run
    ensure
      $LOAD_PATH.replace(load_path) if load_path
      described_class.remove_missing_bundler_load_paths!(0)
    end

    before do
      $LOAD_PATH.unshift(*missing_and_installed_paths)
      described_class.remove_missing_bundler_load_paths!(2)
    end

    it "removes paths that do not exist" do
      expect($LOAD_PATH).not_to include(missing_and_installed_paths.first)
    end

    it "adds paths back in their original order once they exist" do
      FileUtils.mkdir_p missing_and_installed_paths.first
      described_class.add_installed_bundler_load_paths!
      expect($LOAD_PATH.first(2)).to eq(missing_and_installed_paths)
    end
  end

  describe "::install_gem!" do
    sig { returns(Gem::Specification) }
    let(:spec) do
      dependency_spec = instance_double(Gem::Specification, require_paths: ["lib"],
                                                            full_gem_path: "/gems/dependency-1.0")
      instance_double(Gem::Specification,
                      require_paths:        ["lib", "ext"],
                      full_gem_path:        "/gems/example-1.0",
                      runtime_dependencies: [instance_double(Gem::Dependency, to_specs: [dependency_spec])])
    end

    around do |example|
      load_path = $LOAD_PATH.dup
      example.run
    ensure
      $LOAD_PATH.replace(load_path) if load_path
    end

    it "puts an installed gem and its runtime dependencies first in the load path", :aggregate_failures do
      allow(Gem::Specification).to receive(:find_all_by_name).with("example", "1.0").and_return([spec])
      expect(Gem).not_to receive(:install)

      described_class.install_gem!("example", version: "1.0", setup_gem_environment: false)

      expect($LOAD_PATH.first(3))
        .to eq(["/gems/dependency-1.0/lib", "/gems/example-1.0/ext", "/gems/example-1.0/lib"])
    end

    context "when the gem is not installed" do
      before do
        allow(Gem::Specification).to receive(:find_all_by_name).with("example", nil).and_return([])
      end

      it "announces and installs it without documentation", :aggregate_failures do
        allow(Gem).to receive(:install)
          .with("example", nil, document: [], build_args: [], env_shebang: true)
          .and_return([spec])

        expect { described_class.install_gem!("example", setup_gem_environment: false) }
          .to output("==> Installing 'example' gem\n").to_stderr
        expect($LOAD_PATH.first(3)).to include("/gems/example-1.0/lib")
      end

      it "exits when its dependencies cannot be satisfied" do
        unsatisfiable = Gem::Resolver::DependencyRequest.new(Gem::Dependency.new("example"), nil)
        allow(Gem).to receive(:install).and_raise(Gem::UnsatisfiableDependencyError.new(unsatisfiable))

        expect { described_class.install_gem!("example", setup_gem_environment: false) }
          .to raise_error(SystemExit)
          .and output(a_string_ending_with("Error: failed to install the 'example' gem.\n")).to_stderr
      end
    end
  end

  # Everything that reads or writes vendored gems runs in a separate process
  # against this library, never in the test process against the real one.
  context "with a throwaway Homebrew library", :integration_test do
    sig { returns(Pathname) }
    let(:library) { (mktmpdir/"Library").tap(&:mkpath).realpath }

    sig { returns(Pathname) }
    def gem_home = library/"Homebrew/vendor/bundle/ruby/#{RbConfig::CONFIG.fetch("ruby_version")}"

    sig { returns(Pathname) }
    def gem_groups_file = gem_home.parent/".homebrew_gem_groups"

    sig { returns(T::Array[String]) }
    def bundle_log = (gem_home/"bin/bundle.log").readlines(chomp: true)

    # Leaves behind what `bundle install` does for a gem.
    sig { params(name: String).void }
    def install_gem(name)
      gemspec = gem_home/"specifications/#{name}-1.0.gemspec"
      gemspec.write <<~RUBY
        Gem::Specification.new do |s|
          s.name = "#{name}"
          s.version = "1.0"
          s.files = ["lib/#{name}.rb"]
        end
      RUBY
      gem_directory = gem_home/"gems/#{name}-1.0"
      (gem_directory/"lib").mkpath
      (gem_directory/"lib/#{name}.rb").write("")
      package = (gem_home/"cache/#{name}-1.0.gem").to_s
      Gem::DefaultUserInteraction.use_ui(Gem::SilentUI.new) do
        gem_directory.cd { Gem::Package.build(Gem::Specification.load(gemspec.to_s), true, false, package) }
      end
    end

    sig { params(args: String, env: T::Hash[String, String]).returns([String, String, Process::Status]) }
    def gem_setup(*args, env: {})
      ruby_script(TEST_FIXTURE_DIR/"scripts/isolated_gem_setup.rb", library.to_s, *args, env: {
        "HOME"                       => mktmpdir.to_s,
        "HOMEBREW_CACHE"             => mktmpdir.to_s,
        "HOMEBREW_BUNDLE_USER_CACHE" => nil,
        "GEM_HOME"                   => nil,
        "GEM_PATH"                   => nil,
      }.merge(env))
    end

    before do
      %w[bin cache specifications].each { |directory| (gem_home/directory).mkpath }
      (library/"Homebrew/Gemfile").write <<~RUBY
        source "https://rubygems.org"

        gem "intact"

        group :style do
          gem "incomplete"
        end

        group :tests do
          gem "malformed"
        end
      RUBY
      (library/"Homebrew/Gemfile.lock").write <<~EOS
        GEM
          remote: https://rubygems.org/
          specs:
            incomplete (1.0)
            intact (1.0)
            malformed (1.0)

        PLATFORMS
          ruby

        DEPENDENCIES
          incomplete
          intact
          malformed
      EOS
      # Stands in for Bundler so that nothing is resolved, downloaded or removed.
      (gem_home/"bin/bundle").write <<~SH
        #!/bin/sh
        echo "$1 BUNDLE_WITH=$BUNDLE_WITH BUNDLE_FROZEN=$BUNDLE_FROZEN BUNDLE_USER_CACHE=$BUNDLE_USER_CACHE" >>"$0.log"
        [ "$1" != "$FAKE_BUNDLE_FAILS" ]
      SH
      FileUtils.chmod "+x", gem_home/"bin/bundle"
    end

    describe "::install_bundler_gems!" do
      it "cleans unused gems and remembers the valid groups it installed", :aggregate_failures do
        install_gem("intact")
        gem_groups_file.write("style\nremoved")
        user_cache = mktmpdir.to_s

        _, _, status = gem_setup("install", "tests", env: { "HOMEBREW_BUNDLE_USER_CACHE" => user_cache })

        environment = "BUNDLE_WITH=style tests BUNDLE_FROZEN=true BUNDLE_USER_CACHE=#{user_cache}"
        expect([status.success?, bundle_log]).to eq([true, ["check #{environment}", "clean #{environment}"]])
        expect(gem_groups_file.read).to eq("style\ntests")
      end

      it "reinstalls gems whose files no longer match their package", :aggregate_failures do
        %w[intact incomplete malformed].each { |name| install_gem(name) }
        (gem_home/"gems/incomplete-1.0/lib/incomplete.rb").unlink
        (gem_home/"cache/malformed-1.0.gem").write("not a gem")
        (gem_home/".homebrew_vendor_version").write("0")

        gem_setup("install")

        expect(bundle_log.map { it.split.first }).to eq(["check", "install"])
        expect((gem_home/"specifications").children.map { it.basename.to_s }).to eq(["intact-1.0.gemspec"])
        expect(gem_home/"cache/malformed-1.0.gem").not_to exist
        expect((gem_home/".homebrew_vendor_version").read).to match(/\A[1-9]\d*\z/)
      end

      it "only warns when `bundle` fails and failures are tolerated", :aggregate_failures do
        _, stderr, status = gem_setup("install", "--only-warn-on-failure", env: { "FAKE_BUNDLE_FAILS" => "clean" })

        expect([stderr, status.success?])
          .to match([a_string_ending_with("Warning: failed to run `#{gem_home}/bin/bundle clean`!\n"), true])
        expect(gem_groups_file).not_to exist
      end

      it "restores the environment unless it is wanted for the caller's own commands" do
        stdout, = gem_setup("install", "--no-setup-path", env: { "GEM_HOME" => "/caller/gems" })

        expect(stdout).to end_with("GEM_HOME=/caller/gems BUNDLE_GEMFILE=\n")
      end

      it "exits with an error when `bundle` fails" do
        _, stderr, status = gem_setup("install", env: { "FAKE_BUNDLE_FAILS" => "clean" })

        expect([stderr, status.exitstatus])
          .to match([a_string_ending_with("Error: failed to run `#{gem_home}/bin/bundle clean`!\n"), 1])
      end
    end

    describe "::forget_user_gem_groups!" do
      it "empties the stored groups" do
        gem_groups_file.write("style\ntests")

        _, _, status = gem_setup("forget")

        expect([status.success?, gem_groups_file.read]).to eq([true, ""])
      end
    end

    it "reports through Homebrew's output helpers once they are defined" do
      stdout, = gem_setup("output")

      expect(stdout).to eq <<~EOS
        Homebrew.ohai: installing
        Homebrew.opoo: install failed
        Homebrew.odie: cannot continue
      EOS
    end
  end
end
