# typed: true
# frozen_string_literal: true

RSpec.describe Cask::CaskLoader, :cask do
  describe "::loader_for" do
    let(:tap) { CoreCaskTap.instance }

    context "when a cask is renamed" do
      let(:old_token) { "version-newest" }
      let(:new_token) { "version-latest" }

      let(:api_casks) do
        [old_token, new_token].to_h do |token|
          hash = described_class.load(new_token).to_hash_with_variations
          json = JSON.pretty_generate(hash)
          cask_json = JSON.parse(json)

          [token, cask_json.except("token")]
        end
      end
      let(:cask_renames) do
        { old_token => new_token }
      end

      before do
        allow(Homebrew::API).to receive_messages(cask_tokens: api_casks.keys, cask_renames:)
        allow(Homebrew::API).to receive(:cask_token?) { |token| api_casks.key?(token) }
        allow(Homebrew::API::Cask)
          .to receive(:all_casks)
          .and_return(api_casks)

        allow(tap).to receive(:cask_renames)
          .and_return(cask_renames)
      end

      it "warns about the short token without the API", :aggregate_failures, :no_api do
        expect do
          expect(described_class.loader_for("version-newest")).to be_a Cask::CaskLoader::FromPathLoader
        end.to output(/version-newest was renamed to version-latest/).to_stderr
      end

      it "warns about the full token without the API", :aggregate_failures, :no_api do
        expect do
          expect(described_class.loader_for("homebrew/cask/version-newest")).to be_a Cask::CaskLoader::FromPathLoader
        end.to output(/version-newest was renamed to version-latest/).to_stderr
      end

      it "warns when using the short token when using the API", :aggregate_failures do
        expect do
          expect(described_class.loader_for("version-newest")).to be_a Cask::CaskLoader::FromAPILoader
        end.to output(/version-newest was renamed to version-latest/).to_stderr
      end

      it "warns about the full token with the API", :aggregate_failures do
        expect do
          expect(described_class.loader_for("homebrew/cask/version-newest")).to be_a Cask::CaskLoader::FromAPILoader
        end.to output(/version-newest was renamed to version-latest/).to_stderr
      end
    end

    context "when using the API" do
      it "does not load from the API when there is an infinite tap migration loop" do
        token = "foo"
        core_tap = CoreTap.instance
        allow(Homebrew::API).to receive(:cask_token?).and_return(true)
        allow(tap).to receive_messages(cask_renames: {}, tap_migrations: { token => core_tap.name })
        allow(core_tap).to receive(:tap_migrations).and_return({ token => tap.name })

        expect(described_class.loader_for("#{tap}/#{token}")).not_to be_a Cask::CaskLoader::FromAPILoader
      end
    end
  end

  describe "::loader_for when not using the API and a cask is migrated", :no_api do
    def token = "local-caffeine"

    let(:core_tap) { CoreTap.instance }
    let(:core_cask_tap) { CoreCaskTap.instance }
    let(:old_tap) { raise "each context must define `old_tap`" }
    let(:new_tap) { raise "each context must define `new_tap`" }

    before do
      tap_migrations = {
        token => new_tap.name,
      }
      old_tap.path.mkpath
      new_tap.path.mkpath
      (old_tap.path/"tap_migrations.json").write tap_migrations.to_json
    end

    context "to a cask in another tap" do
      # Can't use local-caffeine. It is a fixture in the :core_cask_tap and would take precedence over :new_tap.
      def token = "some-cask"

      let(:old_tap) { Tap.fetch("homebrew", "foo") }
      let(:new_tap) { Tap.fetch("homebrew", "bar") }

      let(:cask_file) { new_tap.cask_dir/"#{token}.rb" }

      before do
        new_tap.cask_dir.mkpath
        FileUtils.touch cask_file
      end

      # FIXME
      # It would be preferable not to print a warning when installing with the short token
      it "warns when loading the short token" do
        expect do
          described_class.loader_for(token)
        end.to output(%r{Cask #{old_tap}/#{token} was renamed to #{new_tap}/#{token}\.}).to_stderr
      end

      it "warns with the canonical token when loading an uppercase short token" do
        expect do
          described_class.loader_for(token.upcase)
        end.to output(%r{Cask #{old_tap}/#{token} was renamed to #{new_tap}/#{token}\.}).to_stderr
      end

      it "does not warn when loading the full token in the new tap" do
        expect do
          described_class.loader_for("#{new_tap}/#{token}")
        end.not_to output.to_stderr
      end

      it "warns when loading the full token in the old tap" do
        expect do
          described_class.loader_for("#{old_tap}/#{token}")
        end.to output(%r{Cask #{old_tap}/#{token} was renamed to #{new_tap}/#{token}\.}).to_stderr
      end

      it "raises when the migrated tap is not installed", :aggregate_failures do
        FileUtils.rm_rf new_tap.path

        expect(new_tap).not_to receive(:ensure_installed!)

        expect { described_class.load("#{old_tap}/#{token}") }
          .to raise_error(Cask::TapCaskUnavailableError, /If you trust this tap/)
      end
    end

    context "to a formula in the default tap" do
      let(:old_tap) { core_cask_tap }
      let(:new_tap) { core_tap }

      let(:formula_file) { new_tap.formula_dir/"#{token}.rb" }

      before do
        new_tap.formula_dir.mkpath
        FileUtils.touch formula_file
      end

      it "does not warn when loading the short token" do
        expect do
          described_class.loader_for(token)
        end.not_to output.to_stderr
      end
    end

    context "to a formula in another tap" do
      def token = "some-cask"

      let(:old_tap) { Tap.fetch("homebrew", "foo") }
      let(:new_tap) { Tap.fetch("homebrew", "bar") }

      let(:formula_file) { new_tap.formula_dir/"#{token}.rb" }

      before do
        new_tap.formula_dir.mkpath
        FileUtils.touch formula_file
      end

      it "does not warn when loading the short token" do
        expect do
          described_class.loader_for(token)
        end.not_to output.to_stderr
      end
    end

    context "to the default tap" do
      let(:old_tap) { core_tap }
      let(:new_tap) { core_cask_tap }

      let(:cask_file) { new_tap.cask_dir/"#{token}.rb" }

      before do
        new_tap.cask_dir.mkpath
        FileUtils.touch cask_file
      end

      it "does not warn when loading the short token" do
        expect do
          described_class.loader_for(token)
        end.not_to output.to_stderr
      end

      it "does not warn when loading the full token in the default tap" do
        expect do
          described_class.loader_for("#{new_tap}/#{token}")
        end.not_to output.to_stderr
      end

      it "warns when loading the full token in the old tap" do
        expect do
          described_class.loader_for("#{old_tap}/#{token}")
        end.to output(%r{Cask #{old_tap}/#{token} was renamed to #{token}\.}).to_stderr
      end

      it "stops recursing when there is an infinite tap migration loop" do
        (new_tap.path/"tap_migrations.json").write({
          token => old_tap.name,
        }.to_json)

        expect do
          described_class.loader_for("#{new_tap}/#{token}")
        end.not_to output.to_stderr
      end
    end
  end

  describe "::find_cask_in_tap" do
    let(:tap) { CoreCaskTap.instance }

    context "when using the API" do
      before do
        tokens = %w[local-caffeine font-foo]
        allow(Homebrew::API).to receive(:cask_tokens).and_return(tokens)
        allow(Homebrew::API).to receive(:cask_token?) { |token| tokens.include?(token) }
        tap.clear_cache
      end

      after { tap.clear_cache }

      it "returns the same paths as the tap's cask files", :aggregate_failures do
        expect(described_class.find_cask_in_tap("local-caffeine", tap)).to eq tap.cask_dir/"l/local-caffeine.rb"
        tap.cask_files_by_name.each do |token, path|
          expect(described_class.find_cask_in_tap(token, tap)).to eq path
        end
      end

      it "returns an unsharded path for an unknown cask" do
        expect(described_class.find_cask_in_tap("missing", tap)).to eq tap.cask_dir/"missing.rb"
      end
    end
  end

  describe "::load_from_installed_caskfile" do
    let(:caskfile) do
      (Cask::Caskroom.path/"stubbed/.metadata/1.0/20250101000000.000/Casks").tap(&:mkpath)/"stubbed.json"
    end

    before { caskfile.write("{}") }

    it "falls back to the API for missing artifacts by default" do
      allow(Cask::CaskLoader::FromAPILoader).to receive(:try_new).and_call_original
      allow(Cask::CaskLoader::FromAPILoader).to receive(:try_new).with("stubbed").and_return(
        instance_double(Cask::CaskLoader::FromAPILoader, load: Cask::Cask.new("stubbed") { app "Stubbed.app" }),
      )

      expect(described_class.load_from_installed_caskfile(caskfile).artifacts_list(uninstall_only: true))
        .to eq([{ app: ["Stubbed.app"] }])
    end

    it "does not consult the API when api_fallback is disabled", :aggregate_failures do
      expect(Homebrew::API).not_to receive(:cask_token?)

      expect(described_class.load_from_installed_caskfile(caskfile, api_fallback: false).artifacts_list)
        .to be_empty
    end

    it "depends on the formulae recorded in the install receipt" do
      (Cask::Caskroom.path/"stubbed/.metadata/INSTALL_RECEIPT.json").write JSON.generate({
        "runtime_dependencies" => { "formula" => [{ "full_name" => "foo", "declared_directly" => true }] },
      })

      expect(described_class.load_from_installed_caskfile(caskfile, api_fallback: false).depends_on.formula)
        .to eq(["foo"])
    end

    it "depends on the formulae recorded in a receipt written by the same process" do
      tab = Cask::Tab.empty
      tab.tabfile = Cask::Caskroom.path/"stubbed/.metadata/INSTALL_RECEIPT.json"
      tab.runtime_dependencies = { formula: [{ "full_name" => "foo", "declared_directly" => true }] }
      tab.write

      expect(described_class.load_from_installed_caskfile(caskfile, api_fallback: false).depends_on.formula)
        .to eq(["foo"])
    end
  end

  describe "::load" do
    it "treats a name that is not a string as unavailable when falling back to an installed cask" do
      # Sorbet would otherwise reject the wrong type statically.
      name = T.unsafe(:foo) # rubocop:disable Sorbet/ForbidTUnsafe

      expect { described_class.load(name, warn: false, fallback_to_installed: true) }
        .to raise_error(Cask::CaskUnavailableError)
    end
  end

  describe "::load_prefer_installed" do
    let(:foo_tap) { Tap.fetch("user", "foo") }
    let(:bar_tap) { Tap.fetch("user", "bar") }

    let(:blank_tab) { instance_double(Cask::Tab, tap: nil) }
    let(:installed_tab) { instance_double(Cask::Tab, tap: bar_tap) }

    let(:load_args) { { config: nil, warn: true } }

    before do
      cask_with_foo_tap = instance_double(Cask::Cask, token: "test-cask", tap: foo_tap)
      allow(described_class).to receive(:load).with("test-cask", load_args).and_return(cask_with_foo_tap)
      allow(described_class).to receive(:load).with("user/foo/test-cask", load_args).and_return(cask_with_foo_tap)
      allow(described_class).to receive(:load).with("user/bar/test-cask", load_args)
                                              .and_return(instance_double(Cask::Cask, token: "test-cask",
                                                                                      tap:   bar_tap))
    end

    it "returns the correct cask when no tap is specified and no tab exists", :aggregate_failures do
      allow_any_instance_of(Cask::Cask).to receive(:tab).and_return(blank_tab)
      expect(described_class).to receive(:load).with("test-cask", load_args)

      expect(described_class.load_prefer_installed("test-cask").tap).to eq(foo_tap)
    end

    it "returns the correct cask when no tap is specified and the tab is unreadable", :aggregate_failures do
      allow_any_instance_of(Cask::Cask).to receive(:tab).and_raise(JSON::ParserError)
      expect(described_class).to receive(:load).with("test-cask", load_args)

      expect(described_class.load_prefer_installed("test-cask").tap).to eq(foo_tap)
    end

    it "returns the correct cask when no tap is specified and the tab's tap is invalid", :aggregate_failures do
      invalid_tab = instance_double(Cask::Tab)
      allow(invalid_tab).to receive(:tap).and_raise(Tap::InvalidNameError)
      allow_any_instance_of(Cask::Cask).to receive(:tab).and_return(invalid_tab)
      expect(described_class).to receive(:load).with("test-cask", load_args)

      expect(described_class.load_prefer_installed("test-cask").tap).to eq(foo_tap)
    end

    it "returns the correct cask when no tap is specified but a tab exists", :aggregate_failures do
      allow_any_instance_of(Cask::Cask).to receive(:tab).and_return(installed_tab)
      expect(described_class).to receive(:load).with("user/bar/test-cask", load_args)

      expect(described_class.load_prefer_installed("test-cask").tap).to eq(bar_tap)
    end

    it "returns the correct cask when a tap is specified and no tab exists", :aggregate_failures do
      allow_any_instance_of(Cask::Cask).to receive(:tab).and_return(blank_tab)
      expect(described_class).to receive(:load).with("user/bar/test-cask", load_args)

      expect(described_class.load_prefer_installed("user/bar/test-cask").tap).to eq(bar_tap)
    end

    it "returns the correct cask when no tap is specified and a tab exists", :aggregate_failures do
      allow_any_instance_of(Cask::Cask).to receive(:tab).and_return(installed_tab)
      expect(described_class).to receive(:load).with("user/foo/test-cask", load_args)

      expect(described_class.load_prefer_installed("user/foo/test-cask").tap).to eq(foo_tap)
    end

    it "does not retry an unavailable qualified name without its tap" do
      allow_any_instance_of(Cask::Cask).to receive(:tab).and_return(blank_tab)
      allow(described_class).to receive(:load).with("user/bar/test-cask", load_args)
                                              .and_raise(Cask::CaskUnavailableError.new("test-cask", bar_tap))

      expect { described_class.load_prefer_installed("user/bar/test-cask") }
        .to raise_error(Cask::CaskUnavailableError)
    end

    context "with installed metadata" do
      def caskfile = Cask::Caskroom.path/"test-cask/.metadata/1.0/20250101000000.000/Casks/test-cask.rb"

      before do
        caskfile.dirname.mkpath
        caskfile.write 'cask "test-cask" do version "1.0" end'
        allow_any_instance_of(Cask::Cask).to receive(:tab).and_return(installed_tab)
        allow(described_class).to receive(:load).with("user/bar/test-cask", load_args)
                                                .and_raise(Cask::CaskUnavailableError.new("test-cask", bar_tap))
      end

      it "uses matching installed metadata when the recorded tap is unavailable", :trust_store do
        Homebrew::Trust.trust!(:cask, "user/bar/test-cask")

        expect(described_class.load_prefer_installed("test-cask").sourcefile_path).to eq(caskfile)
      end

      it "does not use another tap's installed metadata" do
        allow(described_class).to receive(:load).with("test-cask", load_args)
                                                .and_raise(Cask::CaskUnavailableError.new("test-cask"))
        allow(described_class).to receive(:load).with("user/foo/test-cask", load_args)
                                                .and_raise(Cask::CaskUnavailableError.new("test-cask", foo_tap))

        expect { described_class.load_prefer_installed("user/foo/test-cask") }
          .to raise_error(Cask::CaskUnavailableError)
      end

      it "propagates unreadable definitions instead of using installed metadata" do
        allow(described_class).to receive(:load).with("user/bar/test-cask", load_args)
                                                .and_raise(Cask::CaskUnreadableError.new("test-cask", "invalid Ruby"))

        expect { described_class.load_prefer_installed("user/bar/test-cask") }
          .to raise_error(Cask::CaskUnreadableError)
      end
    end
  end

  describe "FromPathLoader" do
    context "with sensitive environment variables" do
      let(:cask_token) { "sensitive-env" }

      it "masks them while evaluating casks" do
        cask_file = mktmpdir/"#{cask_token}.rb"
        cask_file.write <<~RUBY
          cask "#{cask_token}" do
            version "1.0.0"
            sha256 "1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef"

            url "https://example.com/app.dmg"
            name "Sensitive Env"
            desc ENV.fetch("HOMEBREW_SECRET_TOKEN", "") == "password" ? "Secret leaked" : "Secret masked"
            homepage "https://example.com"

            app "App.app"
          end
        RUBY

        ENV["HOMEBREW_SECRET_TOKEN"] = "password"
        cask = Cask::CaskLoader::FromPathLoader.new(cask_file).load(config: nil)

        expect([cask.desc, ENV.fetch("HOMEBREW_SECRET_TOKEN", nil)]).to eq(["Secret masked", "password"])
      end
    end

    context "with a GitHub API token" do
      let(:cask_token) { "github-token-env" }

      it "allows the token while evaluating casks" do
        cask_file = mktmpdir/"#{cask_token}.rb"
        cask_file.write <<~RUBY
          cask "#{cask_token}" do
            version "1.0.0"
            sha256 "1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef"

            url "https://example.com/app.dmg"
            name "GitHub Token Env"
            desc ENV.key?("HOMEBREW_GITHUB_API_TOKEN") ? "Token present" : "Token absent"
            homepage "https://example.com"

            app "App.app"
          end
        RUBY

        ENV["HOMEBREW_GITHUB_API_TOKEN"] = "github-token"
        cask = Cask::CaskLoader::FromPathLoader.new(cask_file).load(config: nil)

        expect(cask.desc).to eq("Token present")
      end
    end

    describe ".from_path" do
      let(:trusted_tap) { Tap.fetch("thirdparty", "trusted-links") }

      let(:linked_path) { trusted_tap.cask_dir/"linked-cask.rb" }

      before do
        ENV["HOMEBREW_REQUIRE_TAP_TRUST"] = "1"
        trusted_tap
        untrusted_tap = Tap.fetch("thirdparty", "untrusted-targets")
        target_path = write_test_file(untrusted_tap.cask_dir/"linked-cask.rb", 'raise "untrusted cask evaluated"')

        linked_path.dirname.mkpath
        linked_path.make_relative_symlink(target_path)
        Homebrew::Trust.trust!(:tap, trusted_tap)
      end

      after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"thirdparty" }

      it "rejects a trusted tap's symlink to an untrusted cask before evaluation", :trust_store do
        expect { described_class.from_path(linked_path) }
          .to raise_error(Homebrew::UntrustedTapError, %r{thirdparty/untrusted-targets})
      end
    end

    context "when trust is enabled" do
      let!(:test_tap) { Tap.fetch("thirdparty", "foo") }

      let(:cask_token) { "sensitive-env" }

      let(:cask_file) { test_tap.cask_dir/"#{cask_token}.rb" }

      before do
        cask_file.dirname.mkpath
        cask_file.write <<~RUBY
          cask "#{cask_token}" do
            version "1.0.0"
            sha256 "1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef"

            url "https://example.com/app.dmg"
            name "Sensitive Env"
            desc "Sensitive Env"
            homepage "https://example.com"

            app "App.app"
          end
        RUBY
      end

      after do
        Homebrew::Trust.clear!(:cask)
        FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"thirdparty"
      end

      it "refuses untrusted third-party tap casks", :aggregate_failures, :trust_store do
        expect { Cask::CaskLoader::FromPathLoader.new(cask_file).load(config: nil) }
          .to raise_error(Homebrew::UntrustedTapError, %r{thirdparty/foo})

        Homebrew::Trust.trust!(:cask, "thirdparty/foo/sensitive-env")

        expect(Cask::CaskLoader::FromPathLoader.new(cask_file).load(config: nil).full_name)
          .to eq("thirdparty/foo/sensitive-env")
      end
    end

    describe "loading a cask with a removed DSL method" do
      let(:tmpdir) { mktmpdir }
      let(:cask_token) { "removed-method-cask" }
      let(:cask_file) { tmpdir/"#{cask_token}.rb" }
      let(:cask_content) do
        <<~RUBY
          cask "#{cask_token}" do
            version "1.0.0"
            sha256 "1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef"

            url "https://example.com/app.dmg"
            appcast "https://example.com/appcast.xml"
            name "Removed Method Cask"
            homepage "https://example.com"

            app "App.app"
          end
        RUBY
      end

      before do
        tmpdir.mkpath
        cask_file.write(cask_content)
      end

      after do
        tmpdir.rmtree if tmpdir.exist?
      end

      it "raises CaskInvalidError" do
        loader = Cask::CaskLoader::FromPathLoader.new(cask_file)
        expect { loader.load(config: nil) }.to raise_error(Cask::CaskInvalidError)
      end

      it "does not set Homebrew.failed", :aggregate_failures do
        loader = Cask::CaskLoader::FromPathLoader.new(cask_file)
        expect { loader.load(config: nil) }.to raise_error(Cask::CaskInvalidError)
        expect(Homebrew).not_to be_failed
      end

      it "raises CaskUnreadableError when loaded from installed caskfile" do
        loader = Cask::CaskLoader::FromPathLoader.new(cask_file)
        loader.from_installed_caskfile = true
        expect { loader.load(config: nil) }.to raise_error(Cask::CaskUnreadableError, /appcast/)
      end
    end

    describe "loading a cask JSON file with removed conflicts_with keys" do
      let(:tmpdir) { mktmpdir }
      let(:cask_token) { "removed-conflicts-key-cask" }
      let(:cask_file) { tmpdir/"#{cask_token}.json" }
      let(:cask_content) do
        <<~JSON
          {
            "token": "#{cask_token}",
            "full_token": "#{cask_token}",
            "tap": "homebrew/cask",
            "name": [],
            "desc": null,
            "homepage": "https://example.com",
            "url": "https://example.com/#{cask_token}.zip",
            "version": "1.0.0",
            "installed": null,
            "outdated": false,
            "sha256": "1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef",
            "artifacts": [
              {
                "app": [
                  "App.app"
                ]
              }
            ],
            "caveats": null,
            "depends_on": {},
            "conflicts_with": {
              "formula": [
                "some-formula"
              ]
            },
            "container": null,
            "rename": [],
            "auto_updates": null,
            "tap_git_head": "abcdef1234567890abcdef1234567890abcdef12",
            "languages": [],
            "ruby_source_path": "Casks/#{cask_token}.rb",
            "ruby_source_checksum": {
              "sha256": "d3c19b564ee5a17f22191599ad795a6cc9c4758d0e1269f2d13207155b378dea"
            }
          }
        JSON
      end

      before do
        tmpdir.mkpath
        cask_file.write(cask_content)
      end

      after do
        tmpdir.rmtree if tmpdir.exist?
      end

      it "raises CaskInvalidError" do
        loader = Cask::CaskLoader::FromPathLoader.new(cask_file)
        expect { loader.load(config: nil) }.to raise_error(Cask::CaskInvalidError, /Unknown key: :formula/)
      end

      it "raises CaskUnreadableError when loaded from installed caskfile" do
        loader = Cask::CaskLoader::FromPathLoader.new(cask_file)
        loader.from_installed_caskfile = true
        expect { loader.load(config: nil) }.to raise_error(Cask::CaskUnreadableError, /Unknown key: :formula/)
      end
    end
  end

  describe "FromPathLoader with symlinked taps" do
    def cask_token = "testcask"
    let(:tmpdir) { mktmpdir }
    let(:cask_content) do
      <<~RUBY
        cask "#{cask_token}" do
          version "1.0.0"
          sha256 "1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef"

          url "https://example.com/#{cask_token}-\#{version}.dmg"
          name "Test Cask"
          desc "A test cask for symlink testing"
          homepage "https://example.com"

          app "TestCask.app"
        end
      RUBY
    end

    def real_tap_path = tmpdir / "real_tap"
    def homebrew_prefix = tmpdir / "homebrew"
    def taps_dir = homebrew_prefix / "Library" / "Taps" / "testuser"
    def symlinked_tap_path = taps_dir / "homebrew-testtap"
    def cask_file_path = symlinked_tap_path / "Casks" / "#{cask_token}.rb"

    after do
      tmpdir.rmtree if tmpdir.exist?
    end

    before do
      # Create real tap directory structure
      (real_tap_path / "Casks").mkpath
      (real_tap_path / "Casks" / "#{cask_token}.rb").write(cask_content)

      # Create homebrew prefix structure
      taps_dir.mkpath

      # Create symlink to the tap (this simulates what setup-homebrew does)
      symlinked_tap_path.make_symlink(real_tap_path)

      # Set HOMEBREW_LIBRARY to our test prefix for the security check
      stub_const("HOMEBREW_LIBRARY", homebrew_prefix / "Library")
      allow(Homebrew::EnvConfig).to receive(:forbid_packages_from_paths?).and_return(true)
    end

    context "when HOMEBREW_FORBID_PACKAGES_FROM_PATHS is enabled" do
      it "allows loading casks from symlinked taps" do
        expect(described_class.from_path(cask_file_path).token).to eq(cask_token)
      end
    end

    context "when HOMEBREW_FORBID_PACKAGES_FROM_PATHS is disabled" do
      before do
        allow(Homebrew::EnvConfig).to receive(:forbid_packages_from_paths?).and_return(false)
      end

      it "allows loading casks from symlinked taps" do
        expect(described_class.from_path(cask_file_path).token).to eq(cask_token)
      end
    end
  end

  describe "::resolve_installed_artifacts" do
    let(:api_cask) do
      Cask::Cask.new("api-cask") do
        app "API.app"
        uninstall quit: "com.example.api"
      end
    end
    let(:api_artifacts) { [{ uninstall: [{ quit: "com.example.api" }] }, { app: ["API.app"] }] }

    def stub_api_loader(token, loader = instance_double(Cask::CaskLoader::FromAPILoader, load: api_cask))
      allow(Cask::CaskLoader::FromAPILoader).to receive(:try_new).with(token).and_return(loader)
    end

    it "uses uninstall artifacts from the signed API for an untapped cask" do
      stub_api_loader("api-cask")

      expect(described_class.resolve_installed_artifacts("api-cask")).to eq(api_artifacts)
    end

    it "uses uninstall artifacts from the signed API for a core tap cask" do
      stub_api_loader("api-cask")

      expect(described_class.resolve_installed_artifacts("api-cask", tap: CoreCaskTap.instance))
        .to eq(api_artifacts)
    end

    it "recovers from a recorded tap without consulting the API" do
      token = "thirdparty-cask"
      tap = Tap.fetch("thirdparty", "present")
      allow(described_class).to receive(:load).with("#{tap}/#{token}", warn: false).and_return(api_cask)
      allow(Homebrew::API).to receive(:cask_token?).and_raise(ErrorDuringExecution.new(["curl"], status: 22))

      expect(described_class.resolve_installed_artifacts(token, tap:)).to eq(api_artifacts)
    end

    it "recovers from the local core tap when the API is opted out of", :no_api do
      token = "opted-out-cask"
      allow(Cask::CaskLoader::FromNameLoader).to receive(:try_new).with(token, warn: false).and_return(
        instance_double(Cask::CaskLoader::FromAPILoader, load: api_cask),
      )
      allow(Homebrew::API).to receive(:cask_token?).and_raise(ErrorDuringExecution.new(["curl"], status: 22))

      expect(described_class.resolve_installed_artifacts(token, tap: CoreCaskTap.instance)).to eq(api_artifacts)
    end

    it "returns empty artifacts for a removed cask" do
      allow(Homebrew::API).to receive_messages(cask_token?: false, cask_renames: {})

      expect(described_class.resolve_installed_artifacts("removed-cask")).to eq([])
    end

    it "returns empty artifacts when the membership check fails" do
      allow(Homebrew::API).to receive(:cask_token?).and_raise(ErrorDuringExecution.new(["curl"], status: 22))

      expect(described_class.resolve_installed_artifacts("unavailable-membership")).to eq([])
    end

    it "returns empty artifacts when the signed loader fails" do
      token = "unreadable"
      loader = Cask::CaskLoader::FromAPILoader.new(token)
      allow(loader).to receive(:load).and_raise(Cask::CaskError.new("unreadable"))
      stub_api_loader(token, loader)

      expect(described_class.resolve_installed_artifacts(token)).to eq([])
    end

    it "returns empty artifacts when the signed index has no cask payload" do
      token = "missing-payload"
      loader = Cask::CaskLoader::FromAPILoader.new(token)
      allow(loader).to receive(:load).and_raise(KeyError.new("key not found: #{token.inspect}"))
      stub_api_loader(token, loader)

      expect(described_class.resolve_installed_artifacts(token)).to eq([])
    end

    it "returns empty artifacts when the API cannot be loaded" do
      token = "unavailable"
      loader = Cask::CaskLoader::FromAPILoader.new(token)
      allow(loader).to receive(:load).and_raise(SystemExit.new(1))
      stub_api_loader(token, loader)

      expect(described_class.resolve_installed_artifacts(token)).to eq([])
    end

    it "returns empty artifacts when tap lookup is ambiguous" do
      token = "ambiguous"
      allow(Homebrew::API).to receive_messages(cask_token?: false, cask_renames: {})
      allow(Cask::CaskLoader::FromNameLoader).to receive(:try_new).with(token, warn: false)
                                                                  .and_raise(Cask::TapCaskAmbiguityError.new(token,
                                                                                                             []))

      expect(described_class.resolve_installed_artifacts(token)).to eq([])
    end

    it "returns empty artifacts when the recorded tap is unavailable" do
      token = "unavailable-tap"
      tap = Tap.fetch("thirdparty", "missing")
      allow(described_class).to receive(:load).with("#{tap}/#{token}", warn: false)
                                              .and_raise(Cask::TapCaskUnavailableError.new(tap, token))

      expect(described_class.resolve_installed_artifacts(token, tap:)).to eq([])
    end

    it "returns empty artifacts when the recorded tap is untrusted" do
      tap = Tap.fetch("thirdparty", "untrusted")
      allow(described_class).to receive(:load).with("#{tap}/cask", warn: false).and_raise(Homebrew::UntrustedTapError)

      expect(described_class.resolve_installed_artifacts("cask", tap:)).to eq([])
    end
  end

  describe "::recover_from_installed_caskfile" do
    let(:caskroom) { mktmpdir/"Caskroom" }

    before { allow(Cask::Caskroom).to receive(:path).and_return(caskroom) }

    context "with an installation receipt" do
      let(:token) { "recoverable" }

      let(:caskfile) { caskroom/token/".metadata/1.0/20250101000000.000/Casks/#{token}.rb" }

      before do
        caskfile.dirname.mkpath
        caskfile.write("unreadable")
        (caskroom/token/".metadata/INSTALL_RECEIPT.json").write JSON.generate({
          "source"                  => { "version" => "1.0" },
          "uninstall_flight_blocks" => false,
          "uninstall_artifacts"     => [{ "app" => ["Recoverable.app"] }],
        })
      end

      it "reconstructs the installed version and artifacts", :aggregate_failures do
        expect(Homebrew::API).not_to receive(:cask_token?)

        recovered_cask = described_class.recover_from_installed_caskfile(caskfile)

        expect([
          recovered_cask&.version&.to_s,
          recovered_cask&.artifacts_list(uninstall_only: true),
        ]).to eq([
          "1.0",
          [{ app: ["Recoverable.app"] }],
        ])
      end
    end

    it "uses the current source when neither the receipt nor the fallback cask has artifacts" do
      caskfile = caskroom/"no-receipt/.metadata/1.0/20250101000000.000/Casks/no-receipt.rb"
      allow(described_class).to receive(:resolve_installed_artifacts).and_return([{ app: ["Current.app"] }])

      recovered_cask = described_class.recover_from_installed_caskfile(caskfile, fallback_cask: Cask::Cask.new("no-receipt"))

      expect(recovered_cask&.artifacts_list(uninstall_only: true)).to eq([{ app: ["Current.app"] }])
    end

    context "with missing uninstall flight blocks" do
      let(:token) { "flight-block" }

      let(:caskfile) { caskroom/token/".metadata/1.0/20250101000000.000/Casks/#{token}.rb" }

      it "does not reconstruct them", :aggregate_failures do
        caskfile.dirname.mkpath
        caskfile.write("unreadable")
        (caskroom/token/".metadata/INSTALL_RECEIPT.json").write JSON.generate({
          "source"                  => { "version" => "1.0" },
          "uninstall_flight_blocks" => true,
          "uninstall_artifacts"     => [{ "uninstall_preflight" => nil }],
        })
        expect(Homebrew::API).not_to receive(:cask_token?)

        expect(described_class.recover_from_installed_caskfile(caskfile)).to be_nil
      end
    end

    context "when the reconstructed metadata remains invalid" do
      let(:token) { "still-invalid" }

      let(:caskfile) { caskroom/token/".metadata/1.0/20250101000000.000/Casks/#{token}.rb" }

      before do
        caskfile.dirname.mkpath
        caskfile.write("unreadable")
        (caskroom/token/".metadata/INSTALL_RECEIPT.json").write JSON.generate({
          "source"              => { "version" => "1.0" },
          "uninstall_artifacts" => [{ "app" => ["Still Invalid.app"] }],
        })
      end

      it "returns nil" do
        allow(Cask::CaskLoader::FromAPILoader).to receive(:new)
          .and_raise(Cask::CaskInvalidError.new(token, "invalid recovered metadata"))

        expect(described_class.recover_from_installed_caskfile(caskfile)).to be_nil
      end
    end
  end

  describe "::tap_cask_token_type when a cask is migrated to another token in the same tap", :no_api do
    let(:tap) { Tap.fetch("homebrew", "foo") }

    before do
      tap.cask_dir.mkpath
      FileUtils.touch tap.cask_dir/"new-cask.rb"
      (tap.path/"tap_migrations.json").write({ "old-cask" => "new-cask" }.to_json)
    end

    it "resolves the new token and warns about the rename", :aggregate_failures do
      resolved = []

      expect { resolved << described_class.tap_cask_token_type("#{tap}/old-cask", warn: true) }
        .to output(%r{Cask #{tap}/old-cask was renamed to #{tap}/new-cask\.}).to_stderr
      expect(resolved).to eq([["new-cask", tap, :migration]])
    end
  end

  describe "deprecated loader entry points" do
    before do
      ENV["HOMEBREW_DEVELOPER"] = nil
      Homebrew.raise_deprecation_exceptions = false
    end

    test_each_hash({
      Cask::CaskLoader::FromPathLoader     => "Cask::CaskLoader.from_path",
      Cask::CaskLoader::NullLoader         => "Cask::CaskLoader::NullLoader.new",
      Cask::CaskLoader::FromURILoader      => "Cask::CaskLoader.from_path",
      Cask::CaskLoader::FromInstanceLoader => "the existing cask instance",
    }) do |loader_class, replacement|
      context "with #{loader_class}.try_new" do
        it "warns to use its replacement and returns no loader" do
          loaders = []

          aggregate_failures do
            expect { loaders << loader_class.try_new("local-caffeine") }.to output(
              /Calling #{loader_class}\.try_new is deprecated\. Use #{Regexp.escape(replacement)} instead\./,
            ).to_stderr
            expect(loaders).to eq([nil])
          end
        end
      end
    end

    it "FromURILoader.new refuses to load a cask from a URL" do
      expect { Cask::CaskLoader::FromURILoader.new("https://brew.sh/local-caffeine.rb") }
        .to raise_error(Cask::CaskUnavailableError, /Loading casks from URLs is unsupported\./)
    end

    it "FromInstanceLoader.new refuses to wrap an existing cask" do
      expect { Cask::CaskLoader::FromInstanceLoader.new(Cask::Cask.new("local-caffeine")) }
        .to raise_error(Cask::CaskUnavailableError, /Use the existing cask instance directly\./)
    end
  end
end
