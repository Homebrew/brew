# typed: false
# frozen_string_literal: true

require "formula"
require "formula_installer"
require "utils/bottles"

RSpec.describe Formulary do
  before { allow(described_class).to receive(:odeprecated) }

  def formula_name = "testball_bottle"
  sig { returns(Pathname) }
  let(:formula_path) { CoreTap.instance.new_formula_path(formula_name) }
  let(:formula_content) do
    <<~RUBY
      class #{described_class.class_s(formula_name)} < Formula
        url "file://#{TEST_FIXTURE_DIR}/tarballs/testball-0.1.tbz"
        sha256 TESTBALL_SHA256

        bottle do
          root_url "file://#{bottle_dir}"
          sha256 cellar: :any_skip_relocation, #{Utils::Bottles.tag}: "d7b9f4e8bf83608b71fe958a99f19f2e5e68bb2582965d32e41759c24f1aef97"
        end

        def install
          prefix.install "bin"
          prefix.install "libexec"
        end
      end
    RUBY
  end

  def bottle_dir = TEST_FIXTURE_DIR/"bottles"
  def bottle = bottle_dir/"testball_bottle-0.1.#{Utils::Bottles.tag}.bottle.tar.gz"

  describe "::class_s" do
    it "replaces '+' with 'x'" do
      expect(described_class.class_s("foo++")).to eq("Fooxx")
    end

    it "converts a string with dots to PascalCase" do
      expect(described_class.class_s("shell.fm")).to eq("ShellFm")
    end

    it "converts a string with hyphens to PascalCase" do
      expect(described_class.class_s("pkg-config")).to eq("PkgConfig")
    end

    it "converts a string with a single letter separated by a hyphen to PascalCase" do
      expect(described_class.class_s("s-lang")).to eq("SLang")
    end

    it "converts a string with underscores to PascalCase" do
      expect(described_class.class_s("foo_bar")).to eq("FooBar")
    end

    it "replaces '@' with 'AT'" do
      expect(described_class.class_s("openssl@1.1")).to eq("OpensslAT11")
    end
  end

  describe "::formula_contents" do
    before do
      formula_path.dirname.mkpath
      formula_path.write <<~RUBY
        class TestballBottle < Formula
          on_intel do
            url "https://example.com/intel-1.0.tar.gz"
          end
          on_arm do
            url "https://example.com/arm-1.0.tar.gz"
          end
        end
      RUBY
    end

    it "reads formula source only once across simulated platforms" do
      expect(formula_path).to receive(:open).once.and_call_original

      [:arm, :intel].each do |arch|
        Homebrew::SimulateSystem.with(os: :linux, arch:) do
          described_class.load_formula_from_path(formula_name, formula_path, flags: [], ignore_errors: false)
        end
      end
    end

    it "evaluates a separate formula class for each platform" do
      urls = [:arm, :intel].map do |arch|
        Homebrew::SimulateSystem.with(os: :linux, arch:) do
          described_class.load_formula_from_path(formula_name, formula_path, flags: [], ignore_errors: false).url
        end
      end

      expect(urls).to eq(%w[https://example.com/arm-1.0.tar.gz https://example.com/intel-1.0.tar.gz])
    end

    it "rereads edited source even when its modification time is preserved" do
      updated_source = described_class.formula_contents(formula_path).sub("intel", "other")
      mtime = formula_path.mtime
      formula_path.atomic_write(updated_source)
      File.utime(mtime, mtime, formula_path)

      expect(described_class.formula_contents(formula_path)).to eq(updated_source)
    end

    it "preserves source checksums with a non-UTF-8 default internal encoding" do
      original_internal_encoding = Encoding.default_internal
      formula_path.write "#{formula_path.read}\n# café\n"
      Encoding.default_internal = Encoding::ISO_8859_1

      expect(described_class.from_path(formula_path).ruby_source_checksum.hexdigest)
        .to eq(Digest::SHA256.file(formula_path).hexdigest)
    ensure
      Encoding.default_internal = original_internal_encoding
    end
  end

  describe "::load_formula" do
    context "with ignore_errors and an ArgumentError" do
      let(:formula_class) do
        described_class.load_formula(
          "ignorable-error",
          mktmpdir/"ignorable-error.rb",
          <<~RUBY,
            class IgnorableError < Formula
              raise ArgumentError, "should be ignored"
              url "https://brew.sh/ignorable-error-1.0.tar.gz"
            end
          RUBY
          "IgnorableErrorNamespace",
          flags:         [],
          ignore_errors: true,
        )
      end

      it "continues evaluation after ignorable errors" do
        expect(formula_class.stable.url).to eq("https://brew.sh/ignorable-error-1.0.tar.gz")
      end
    end

    context "with ignore_errors and an invalid autobump reason" do
      let(:formula_class) do
        described_class.load_formula(
          "invalid-autobump-reason",
          mktmpdir/"invalid-autobump-reason.rb",
          <<~RUBY,
            class InvalidAutobumpReason < Formula
              no_autobump! because: :removed_reason
              url "https://brew.sh/invalid-autobump-reason-1.0.tar.gz"
            end
          RUBY
          "InvalidAutobumpReasonNamespace",
          flags:         [],
          ignore_errors: true,
        )
      end

      it "continues evaluation after shared DSL validation errors" do
        expect(formula_class.stable.url).to eq("https://brew.sh/invalid-autobump-reason-1.0.tar.gz")
      end
    end

    context "with an unrecoverable error and ignore_errors" do
      let(:loaded_formula) do
        described_class.load_formula(
          "unreadable-error",
          mktmpdir/"unreadable-error.rb",
          <<~RUBY,
            class UnreadableError < Formula
              nonexistent_dsl_method "foo"
              url "https://brew.sh/unreadable-error-1.0.tar.gz"
            end
          RUBY
          "UnreadableErrorNamespace",
          flags:         [],
          ignore_errors: true,
        )
      end

      it "raises FormulaUnreadableError" do
        expect { loaded_formula }.to raise_error(FormulaUnreadableError)
      end
    end

    context "with sensitive environment variables" do
      let(:formula_class) do
        described_class.load_formula(
          "sensitive-env",
          mktmpdir/"sensitive-env.rb",
          <<~RUBY,
            class SensitiveEnv < Formula
              SECRET_TOKEN_VALUE = ENV.fetch("HOMEBREW_SECRET_TOKEN", nil)
              url "https://brew.sh/sensitive-env-1.0.tar.gz"
            end
          RUBY
          "SensitiveEnvNamespace",
          flags:         [],
          ignore_errors: false,
        )
      end

      before { ENV["HOMEBREW_SECRET_TOKEN"] = "password" }

      it "masks them while evaluating formulae", :aggregate_failures do
        expect(formula_class::SECRET_TOKEN_VALUE).not_to eq("password")
        expect(ENV.fetch("HOMEBREW_SECRET_TOKEN", nil)).to eq("password")
      end
    end

    context "with a GitHub API token" do
      let(:formula_class) do
        described_class.load_formula(
          "github-token-env",
          mktmpdir/"github-token-env.rb",
          <<~RUBY,
            class GithubTokenEnv < Formula
              GITHUB_TOKEN_PRESENT = ENV.key?("HOMEBREW_GITHUB_API_TOKEN")
              url "https://brew.sh/github-token-env-1.0.tar.gz"
            end
          RUBY
          "GithubTokenEnvNamespace",
          flags:         [],
          ignore_errors: false,
        )
      end

      before { ENV["HOMEBREW_GITHUB_API_TOKEN"] = "github-token" }

      it "allows the token while evaluating formulae" do
        expect(formula_class::GITHUB_TOKEN_PRESENT).to be(true)
      end
    end

    context "when a formula prints on a Tier 1 installation" do
      let(:loaded_formula) do
        require "diagnostic"
        allow(Homebrew::Diagnostic).to receive(:support_tier).and_return(1)
        allow(OS).to receive(:third_party_homebrew).and_return(nil)
        stub_const("OS::ISSUES_URL", "https://docs.brew.sh/Troubleshooting")

        described_class.load_formula(
          "printing-formula",
          CoreTap.instance.new_formula_path("printing-formula"),
          <<~RUBY,
            class PrintingFormula < Formula
              puts "Hello from the formula"
              url "https://brew.sh/printing-formula-1.0.tar.gz"
            end
          RUBY
          "PrintingFormulaNamespace",
          flags:         [],
          ignore_errors: false,
        )
      end

      it "points to the tap's issues" do
        expect { loaded_formula }.to output(%r{github\.com/Homebrew/homebrew-core/issues}).to_stderr
      end
    end

    context "with an untrusted formula from a third-party tap" do
      let(:tap) { Tap.fetch("formularytrust", "foo") }

      let(:formula_path) do
        write_test_file(tap.formula_dir/"sensitive-env.rb", <<~RUBY)
          class SensitiveEnv < Formula
            url "https://brew.sh/sensitive-env-1.0.tar.gz"
          end
        RUBY
      end

      let(:full_name) { "#{tap.name}/sensitive-env" }

      before { ENV["HOMEBREW_USER_CONFIG_HOME"] = mktmpdir.to_s }

      after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"formularytrust" }

      it "refuses untrusted third-party tap formulae when trust is enabled", :aggregate_failures do
        expect { described_class.from_path(formula_path) }.to raise_error(Homebrew::UntrustedTapError, /#{tap.name}/)

        Homebrew::Trust.trust!(:formula, full_name)

        expect(described_class.from_path(formula_path).full_name).to eq(full_name)
      end
    end
  end

  describe "dependency metadata round trip" do
    def formula_name = "no-linkage-round-trip"
    let(:formula_content) do
      <<~RUBY
        class NoLinkageRoundTrip < Formula
          desc "Dependency metadata round trip"
          homepage "https://example.com"
          license "MIT"
          url "https://example.com/no-linkage-round-trip-1.0.tar.gz"
          depends_on "shared" => :no_linkage
          depends_on "runtime"

          on_macos do
            depends_on "platform" => :no_linkage
          end
          on_linux do
            depends_on "platform"
          end
          depends_on "multi" => [:build, :test]
          depends_on "runtime" => [:build, :test]

          head do
            url "https://example.com/no-linkage-round-trip.git", branch: "main"
            depends_on "head-tool" => [:test, :no_linkage]
          end
        end
      RUBY
    end

    def mac_tag = Utils::Bottles::Tag.new(system: :sequoia, arch: :arm)
    def linux_tag = Utils::Bottles::Tag.new(system: :linux, arch: :intel)

    def json
      Homebrew::SimulateSystem.with_tag(mac_tag) do
        JSON.parse(JSON.generate(described_class.from_path(formula_path).to_hash_with_variations))
      end
    end

    before do
      stub_const("OnSystem::VALID_OS_ARCH_TAGS", [mac_tag, linux_tag])
      allow(Homebrew::API).to receive_messages(formula_names: [formula_name], formula_aliases: {},
                                               formula_renames: {})
      allow(CoreTap.instance).to receive_messages(git_head: "0" * 40, tap_migrations: {})
      allow(CoreCaskTap.instance).to receive(:tap_migrations).and_return({})
      allow(DevelopmentTools).to receive_messages(needs_libc_formula?: false, needs_compiler_formula?: false)
      formula_path.dirname.mkpath
      formula_path.write formula_content
    end

    test_each([:arm64_sequoia, :x86_64_linux]) do |tag_symbol|
      context "for #{tag_symbol}" do
        let!(:payload) { json }
        let(:tag) { { arm64_sequoia: mac_tag, x86_64_linux: linux_tag }.fetch(tag_symbol) }
        let(:internal_formula_class) do
          struct = Homebrew::API::Formula::FormulaStructGenerator.generate_formula_struct_hash(
            payload, bottle_tag: tag
          )
          internal_json = JSON.parse(JSON.generate(struct.serialize(bottle_tag: tag)))
          restored_struct = Homebrew::API::FormulaStruct.deserialize(internal_json, bottle_tag: tag)
          described_class.load_formula_from_struct!(formula_name, restored_struct,
                                                    api_source: internal_json, tap_git_head: "",
                                                    flags: [], internal_api: true)
        end

        def expect_matching_dependencies(source, restored)
          expect(restored.declared_deps.map { |dep| [dep.name, dep.tags] })
            .to eq(source.declared_deps.map { |dep| [dep.name, dep.tags] })
          expect(restored.to_hash.slice(*source.dependencies_hash.keys)).to eq(source.dependencies_hash)
        end

        test_each([:stable, :head]) do |spec|
          it "preserves #{spec} declarations through the public API", :aggregate_failures do
            Homebrew::SimulateSystem.with_tag(tag) do
              source = described_class.from_path(formula_path, spec)
              restored = described_class::FormulaJSONContentsLoader.new(formula_name, payload).get_formula(spec)
              expect_matching_dependencies(source, restored)
            end
          end

          it "preserves #{spec} declarations through the internal API", :aggregate_failures do
            Homebrew::SimulateSystem.with_tag(tag) do
              source = described_class.from_path(formula_path, spec)
              restored = internal_formula_class.new(formula_name, formula_path, spec)
              expect_matching_dependencies(source, restored)
            end
          end
        end
      end
    end

    it "reads incompatible from the API instead of the requirements" do
      struct = Homebrew::API::FormulaStruct.from_hash({
        "desc"                 => "API formula",
        "homepage"             => "https://example.com",
        "license"              => "MIT",
        "ruby_source_checksum" => "checksum",
        "stable_present"       => true,
        "stable_url_args"      => ["https://example.com/foo-1.0.tar.gz", {}],
        "stable_version"       => "1.0",
        "incompatible"         => true,
      })
      klass = described_class.load_formula_from_struct!(formula_name, struct, api_source: struct.serialize,
                                                        tap_git_head: "", flags: [], internal_api: true)

      expect(klass.new(formula_name, formula_path, :stable).incompatible?).to be(true)
    end

    it "writes an empty overlay when a variation removes the last no_linkage tag" do
      formula_path.write(formula_content.sub('depends_on "shared" => :no_linkage', 'depends_on "shared"'))

      expect(json.fetch("variations").fetch("x86_64_linux").fetch("no_linkage_dependencies")).to eq([])
    end

    it "rejects conflicting declarations in another platform's variation" do
      formula_path.write(formula_content.sub(/depends_on "platform"$/, 'depends_on "shared"'))

      expect { json }.to raise_error(FormulaSpecificationError, /conflicting :no_linkage declarations for "shared"/)
    end
  end

  describe "::factory without the API", :no_api do
    before do
      formula_path.dirname.mkpath
      formula_path.write formula_content
    end

    it "returns a Formula" do
      expect(described_class.factory(formula_name)).to be_a(Formula)
    end

    it "returns a Formula when given a fully qualified name" do
      expect(described_class.factory("homebrew/core/#{formula_name}")).to be_a(Formula)
    end

    it "raises an error if the Formula cannot be found" do
      expect do
        described_class.factory("not_existed_formula")
      end.to raise_error(FormulaUnavailableError)
    end

    context "with sharded Formula directory" do
      let(:formula_name) { "testball_sharded" }
      let(:formula_path) do
        core_tap = CoreTap.instance
        (core_tap.formula_dir/formula_name[0]).mkpath
        core_tap.new_formula_path(formula_name)
      end

      it "returns a Formula" do
        expect(described_class.factory(formula_name)).to be_a(Formula)
      end

      it "returns a Formula when given a fully qualified name" do
        expect(described_class.factory("homebrew/core/#{formula_name}")).to be_a(Formula)
      end
    end

    context "when the Formula has the wrong class" do
      let(:formula_name) { "giraffe" }
      let(:formula_content) do
        <<~RUBY
          class Wrong#{described_class.class_s(formula_name)} < Formula
          end
        RUBY
      end

      it "raises an error" do
        expect do
          described_class.factory(formula_name)
        end.to raise_error(TapFormulaClassUnavailableError)
      end
    end

    it "returns a Formula for an explicit internal path" do
      expect(described_class.from_path(formula_path)).to be_a(Formula)
    end

    it "errors when given a path but paths are disabled" do
      ENV["HOMEBREW_FORBID_PACKAGES_FROM_PATHS"] = "1"
      FileUtils.cp formula_path, HOMEBREW_TEMP
      temp_formula_path = HOMEBREW_TEMP/formula_path.basename
      expect do
        described_class.factory(temp_formula_path.to_s)
      ensure
        temp_formula_path.unlink
      end.to raise_error(FormulaUnavailableError)
    end

    it "rejects file URLs" do
      expect { described_class.factory("file://#{formula_path}") }.to raise_error(FormulaUnavailableError)
    end

    it "errors when given a URL but paths are disabled" do
      ENV["HOMEBREW_FORBID_PACKAGES_FROM_PATHS"] = "1"
      expect do
        described_class.factory("file://#{formula_path}")
      end.to raise_error(FormulaUnavailableError)
    end

    context "when given a cache path" do
      let(:cache_dir) { HOMEBREW_CACHE/"test_formula_cache" }
      let(:cache_formula_path) { cache_dir/formula_path.basename }

      before do
        cache_dir.mkpath
        FileUtils.cp formula_path, cache_formula_path
      end

      after do
        cache_formula_path.unlink if cache_formula_path.exist?
        cache_dir.rmdir if cache_dir.exist?
      end

      it "disallows cache paths when paths are explicitly disabled" do
        ENV["HOMEBREW_FORBID_PACKAGES_FROM_PATHS"] = "1"
        expect do
          described_class.factory(cache_formula_path.to_s)
        end.to raise_error(FormulaUnavailableError)
      end
    end

    context "when given a bottle" do
      subject(:formula) { described_class.from_bottle(bottle) }

      let(:entry) do
        { "bottle" => { "tags" => { Utils::Bottles.tag.to_s => { "tab" => { "built_prefix" => "/custom" } } } } }
      end

      it "does not inherit the tap of a fallback formula" do
        path = write_test_file(Tap.fetch("homebrew/foo").new_formula_path(formula_name), formula_content)
        allow(described_class).to receive(:path).with(formula_name).and_return(path)
        allow(Utils::Bottles).to receive(:formula_contents)
          .and_raise(BottleFormulaUnavailableError.new(bottle, formula_path))
        expect(formula).to have_attributes(tap: nil, full_name: formula_name)
      end

      def load_bottle_json(metadata)
        archive = write_test_file(mktmpdir/bottle.basename, bottle.binread)
        archive.sub(/\.tar\.gz$/, ".json").write(metadata.to_json)
        allow(Utils::Bottles).to receive_messages(receipt_path: nil, formula_contents: formula_content)
        local_formula = described_class.from_bottle(archive)
        local_formula.prefix.mkpath
        [local_formula.tap, Utils::Bottles.load_tab(local_formula)]
      end

      it "reads the core tap from the formula path in the bottle JSON" do
        path = formula_path.relative_path_from(HOMEBREW_REPOSITORY)
        expect(load_bottle_json(formula_name => entry.merge("formula" => { "path" => path })))
          .to match([CoreTap.instance, have_attributes(built_prefix: "/custom")])
      end

      it "reads the tap and receipt from a single matching qualified entry" do
        expect(load_bottle_json("user/repo/other" => {}, "user/repo/#{formula_name}" => entry))
          .to match([Tap.fetch("user/repo"), have_attributes(built_prefix: "/custom")])
      end

      test_each(%w[any any_skip_relocation]) do |cellar|
        it "recognises a relocatable local bottle with cellar #{cellar} and a separate receipt" do
          entry.fetch("bottle")["cellar"] = cellar

          expect(load_bottle_json(formula_name => entry)).to match([nil, have_attributes(bottle_relocatable: true)])
        end
      end

      it "ignores bottle JSON entries for other formulae" do
        expect(load_bottle_json("user/repo/other" => entry))
          .to match([nil, have_attributes(tap: nil, built_prefix: nil)])
      end

      it "uses neither tap nor receipt when multiple bottle JSON entries match" do
        expect(load_bottle_json("user/repo/#{formula_name}" => entry, "other/tap/#{formula_name}" => entry))
          .to match([nil, have_attributes(tap: nil, built_prefix: nil, runtime_dependencies: [])])
      end

      it "ignores an unqualified receipt when another bottle JSON entry matches" do
        expect(load_bottle_json(formula_name => entry, "other/tap/#{formula_name}" => entry))
          .to match([nil, have_attributes(tap: nil, built_prefix: nil)])
      end

      it "reads a unique unqualified receipt even without a tap" do
        expect(load_bottle_json(formula_name => entry)).to match([nil, have_attributes(built_prefix: "/custom")])
      end

      specify do
        expect(formula).to be_a(Formula).and have_attributes(local_bottle_path: eq(bottle.realpath))
      end
    end

    shared_context "with a disabled no_autobump! reason" do
      before do
        stub_const("HOMEBREW_CACHE_FORMULA", HOMEBREW_CACHE/"Formula")
      end

      let(:formula_content) do
        super().sub("\n", "\n  no_autobump! because: :requires_manual_review\n")
      end
    end

    context "with a disabled no_autobump! reason" do
      include_context "with a disabled no_autobump! reason"

      it "rejects the reason in a current formula" do
        expect { described_class.factory(formula_name) }
          .to raise_error(TapFormulaUnreadableError, /'because' argument/)
      end

      it "rejects the reason in a cached current formula" do
        cached_formula = HOMEBREW_CACHE_FORMULA/"#{formula_name}.rb"
        cached_formula.dirname.mkpath
        cached_formula.write(formula_content)

        expect { described_class.from_path(cached_formula) }
          .to raise_error(FormulaUnreadableError, /'because' argument/)
      end

      it "rejects the reason in a current formula loaded while evaluating metadata" do
        expect do
          described_class.from_contents("legacy", mktmpdir/".brew/legacy.rb", <<~RUBY, from_metadata: true)
            class Legacy < Formula
              Formulary.factory(#{formula_name.inspect})
              url "https://brew.sh/legacy-1.0.tar.gz"
            end
          RUBY
        end.to raise_error(TapFormulaUnreadableError, /'because' argument/)
      end

      it "loads the reason from a bottle" do
        allow(Utils::Bottles).to receive(:formula_contents).with(bottle.realpath, name: formula_name)
                                                           .and_return(formula_content)

        expect(described_class.from_bottle(bottle).no_autobump_message).to eq(:requires_manual_review)
      end

      it "loads the reason from a keg formula path for post-install hooks" do
        keg_formula = HOMEBREW_CELLAR/formula_name/"0.1/.brew/#{formula_name}.rb"
        keg_formula.dirname.mkpath
        keg_formula.write(formula_content)

        expect(described_class.from_path(keg_formula).no_autobump_message).to eq(:requires_manual_review)
      end

      it "rejects the reason in a current formula under a .brew directory" do
        current_formula = mktmpdir/".brew/#{formula_name}.rb"
        current_formula.dirname.mkpath
        current_formula.write(formula_content)

        expect { described_class.from_path(current_formula) }
          .to raise_error(FormulaUnreadableError, /'because' argument/)
      end
    end

    context "with a disabled no_autobump! reason and a removed formula" do
      include_context "with a disabled no_autobump! reason"

      let(:keg_path) { HOMEBREW_CELLAR/formula_name/"0.1" }

      before do
        (keg_path/".brew/#{formula_name}.rb").tap { |keg_formula| write_test_file(keg_formula, formula_content) }
        tab = Tab.empty
        tab.tabfile = keg_path/AbstractTab::FILENAME
        tab.write
      end

      it "loads the reason from an installed keg" do
        (HOMEBREW_PREFIX/"opt/#{formula_name}").make_relative_symlink(keg_path)
        formula_path.unlink

        expect(described_class.from_keg(Keg.new(keg_path)).no_autobump_message).to eq(:requires_manual_review)
      end
    end

    context "when given an alias" do
      subject(:formula) { described_class.factory("foo") }

      let(:alias_dir) { CoreTap.instance.alias_dir }
      let(:alias_path) { alias_dir/"foo" }

      before do
        alias_dir.mkpath
        FileUtils.ln_s formula_path, alias_path
      end

      specify do
        expect(formula).to be_a(Formula).and have_attributes(alias_path: eq(alias_path))
      end
    end

    shared_context "with installed Formula" do
      before do
        # don't try to load/fetch gcc/glibc
        allow(DevelopmentTools).to receive_messages(needs_libc_formula?: false, needs_compiler_formula?: false)
      end

      let(:installed_formula) { described_class.from_path(formula_path) }

      let(:installer) { FormulaInstaller.new(installed_formula) }
    end

    context "with installed Formula" do
      include_context "with installed Formula"

      it "returns a Formula when given a rack" do
        installer.fetch
        installer.install

        f = described_class.from_rack(installed_formula.rack)
        expect(f).to be_a(Formula)
      end

      it "returns a Formula when given a Keg" do
        installer.fetch
        installer.install

        keg = Keg.new(installed_formula.prefix)
        f = described_class.current_from_keg(keg)
        expect(f).to be_a(Formula)
      end
    end

    context "with a newer version than the installed keg" do
      let(:keg) { Keg.new(HOMEBREW_CELLAR/formula_name/"0.1") }

      before do
        write_test_file(HOMEBREW_CELLAR/formula_name/"0.1/.brew/#{formula_name}.rb", formula_content)
        formula_path.atomic_write(formula_content.sub("testball-0.1", "testball-0.2"))
      end

      it "returns the installed version for a Keg and the newer version for its rack" do
        versions = [described_class.from_keg(keg), described_class.from_rack(keg.rack)].map { |f| f.version.to_s }

        expect(versions).to eq(["0.1", "0.2"])
      end
    end

    context "with installed Formula and a removed alias" do
      include_context "with installed Formula"

      before do
        keg_path = HOMEBREW_CELLAR/formula_name/"0.1"
        (keg_path/".brew/#{formula_name}.rb").tap { |keg_formula| write_test_file(keg_formula, formula_content) }
        tab = Tab.empty
        tab.tabfile = keg_path/AbstractTab::FILENAME
        tab.write
        (HOMEBREW_PREFIX/"opt/removed-alias").make_relative_symlink(keg_path)
      end

      it "does not load a Formula" do
        described_class.clear_cache

        expect { described_class.factory("removed-alias") }.to raise_error(FormulaUnavailableError)
      end
    end

    it "raises the deprecation of an environment variable that is read while a tap's formula loads" do
      tap = Tap.fetch("homebrew", "foo")
      write_test_file(tap.new_formula_path(formula_name), formula_content)
      ENV["HOMEBREW_NO_REQUIRE_TAP_TRUST"] = "1"

      expect { described_class.factory("#{tap}/#{formula_name}") }
        .to raise_error(MethodDeprecatedError, /HOMEBREW_NO_REQUIRE_TAP_TRUST is deprecated/)
    end

    context "when migrating from a Tap" do
      let(:tap) { Tap.fetch("homebrew", "foo") }
      let(:another_tap) { Tap.fetch("homebrew", "bar") }

      def another_tap_formula_path = another_tap.path/"Formula/#{formula_name}.rb"

      before do
        tap.path.mkpath
        another_tap_formula_path.dirname.mkpath
        another_tap_formula_path.write formula_content
      end

      after do
        FileUtils.rm_rf tap.path
        FileUtils.rm_rf another_tap.path
      end

      it "returns a Formula that has gone through a tap migration into homebrew/core" do
        (tap.path/"tap_migrations.json").write <<~JSON
          {
            "#{formula_name}": "homebrew/core"
          }
        JSON
        formula = described_class.factory("#{tap}/#{formula_name}")
        expect(formula).to be_a(Formula).and have_attributes(tap: eq(CoreTap.instance), path: eq(formula_path))
      end

      it "returns a Formula that has gone through a tap migration into another tap" do
        (tap.path/"tap_migrations.json").write <<~JSON
          {
            "#{formula_name}": "#{another_tap}"
          }
        JSON
        formula = described_class.factory("#{tap}/#{formula_name}")
        expect(formula).to be_a(Formula).and have_attributes(tap: eq(another_tap), path: eq(another_tap_formula_path))
      end

      it "raises when the migrated tap is not installed", :aggregate_failures do
        (tap.path/"tap_migrations.json").write <<~JSON
          {
            "#{formula_name}": "#{another_tap}"
          }
        JSON
        FileUtils.rm_rf another_tap.path

        expect(another_tap).not_to receive(:ensure_installed!)

        expect { described_class.factory("#{tap}/#{formula_name}") }
          .to raise_error(TapFormulaUnavailableError, /If you trust this tap/)
      end
    end

    context "when loading from Tap" do
      let(:tap) { Tap.fetch("homebrew", "foo") }
      let(:formula_path) { tap.path/"Formula/#{formula_name}.rb" }
      let(:alias_dir) { tap.alias_dir }

      def alias_path = alias_dir/"bar"

      before do
        alias_dir.mkpath
        FileUtils.ln_s formula_path, alias_path
      end

      it "returns a Formula when given a name" do
        expect(described_class.factory(formula_name)).to be_a(Formula)
      end

      it "returns a Formula with the correct alias path from a bare or fully qualified Alias name" do
        expect([described_class.factory("bar").alias_path, described_class.factory("#{tap.name}/bar").alias_path])
          .to all(eq(alias_path))
      end

      it "returns the aliased Formula with the alias path when given the path of an Alias" do
        expect(described_class.from_path(alias_path)).to have_attributes(path: formula_path, alias_path:)
      end

      it "returns a Formula that has been migrated to a new name in the same Tap" do
        (tap.path/"tap_migrations.json").write({ "old-testball" => formula_name }.to_json)

        expect(described_class.factory("#{tap}/old-testball")).to have_attributes(name: formula_name, tap:)
      end

      it "raises an error when the Formula cannot be found" do
        expect do
          described_class.factory("#{tap}/not_existed_formula")
        end.to raise_error(TapFormulaUnavailableError)
      end

      it "returns a Formula when given a fully qualified name" do
        expect(described_class.factory("#{tap}/#{formula_name}")).to be_a(Formula)
      end

      it "raises an error if a Formula is in multiple Taps" do
        another_tap = Tap.fetch("homebrew", "bar")
        (another_tap.path/"Formula").mkpath
        (another_tap.path/"Formula/#{formula_name}.rb").write formula_content

        expect { described_class.factory(formula_name) }.to raise_error(TapFormulaAmbiguityError)
      end
    end
  end

  describe "::factory" do
    shared_context "with formula API metadata" do
      def formula_json_contents(extra_items = {})
        {
          formula_name => {
            "name"                     => formula_name,
            "desc"                     => "testball",
            "homepage"                 => "https://example.com",
            "installed"                => [],
            "outdated"                 => false,
            "pinned"                   => false,
            "license"                  => "MIT",
            "revision"                 => 0,
            "version_scheme"           => 0,
            "versions"                 => { "stable" => "0.1" },
            "urls"                     => {
              "stable" => {
                "url"      => "file://#{TEST_FIXTURE_DIR}/tarballs/testball-0.1.tbz",
                "tag"      => nil,
                "revision" => nil,
              },
            },
            "bottle"                   => {
              "stable" => {
                "rebuild"  => 0,
                "root_url" => "file://#{bottle_dir}",
                "files"    => {
                  Utils::Bottles.tag.to_s => {
                    "cellar" => ":any",
                    "url"    => "file://#{bottle_dir}/#{formula_name}",
                    "sha256" => "d7b9f4e8bf83608b71fe958a99f19f2e5e68bb2582965d32e41759c24f1aef97",
                  },
                },
              },
            },
            "keg_only_reason"          => {
              "reason"      => ":provided_by_macos",
              "explanation" => "",
            },
            "build_dependencies"       => ["build_dep"],
            "dependencies"             => ["dep"],
            "test_dependencies"        => ["test_dep"],
            "recommended_dependencies" => ["recommended_dep"],
            "optional_dependencies"    => ["optional_dep"],
            "uses_from_macos"          => ["uses_from_macos_dep"],
            "requirements"             => [
              {
                "name"     => "xcode",
                "cask"     => nil,
                "download" => nil,
                "version"  => "1.0",
                "contexts" => ["build"],
                "specs"    => ["stable"],
              },
            ],
            "conflicts_with"           => ["conflicting_formula"],
            "conflicts_with_reasons"   => ["it does"],
            "link_overwrite"           => ["bin/abc"],
            "linked_keg"               => nil,
            "caveats"                  => "example caveat string\n/$HOME\n$HOMEBREW_PREFIX",
            "service"                  => {
              "name"        => { macos: "custom.launchd.name", linux: "custom.systemd.name" },
              "run"         => ["$HOMEBREW_PREFIX/opt/formula_name/bin/beanstalkd", "test"],
              "run_type"    => "immediate",
              "working_dir" => "/$HOME",
            },
            "ruby_source_path"         => "Formula/#{formula_name}.rb",
            "ruby_source_checksum"     => { "sha256" => "ABCDEFGHIJKLMNOPQRSTUVWXYZ" },
            "tap_git_head"             => "0000000000000000000000000000000000000000",
          }.merge(extra_items),
        }
      end

      before do
        # avoid unnecessary network calls
        allow(Homebrew::API).to receive_messages(formula_names: [formula_name], formula_aliases: {},
                                                 formula_renames: {})
        allow(Homebrew::API::Internal).to receive(:formula_hashes) { Homebrew::API::Formula.all_formulae }
        allow(Homebrew::API::Internal).to receive(:formula_hash) { |name| Homebrew::API::Formula.all_formulae[name] }
        allow(Homebrew::API::Internal).to receive(:formula_name?) do |name|
          Homebrew::API::Formula.all_formulae.key?(name)
        end
        allow(Homebrew::API::Internal).to receive(:formula_struct) do |name|
          Homebrew::API::Formula::FormulaStructGenerator.generate_formula_struct_hash(
            Homebrew::API::Formula.all_formulae.fetch(name),
          )
        end
        allow(Homebrew::API::Internal).to receive(:formula_tap_git_head).and_return("")
        allow(Homebrew::API::Formula).to receive(:all_aliases).and_return({})
        allow(CoreTap.instance).to receive(:tap_migrations).and_return({})
        allow(CoreCaskTap.instance).to receive(:tap_migrations).and_return({})

        # don't try to load/fetch gcc/glibc
        allow(DevelopmentTools).to receive_messages(needs_libc_formula?: false, needs_compiler_formula?: false)
      end
    end

    shared_context "with the API" do
      include_context "with formula API metadata"

      let(:future_date) { Date.today + 365 }

      let(:linux_variations_json) do
        {
          "variations" => {
            "x86_64_linux" => {
              "dependencies" => ["dep"],
            },
          },
        }
      end

      def api_formula
        allow(Homebrew::API::Formula).to receive(:all_formulae).and_return formula_json_contents
        described_class.factory(formula_name)
      end
    end

    context "with the API" do
      include_context "with the API"

      it "returns a Formula loaded from the internal API" do
        expect(api_formula).to be_a(Formula).and have_attributes(
          loaded_from_api?:          true,
          loaded_from_internal_api?: true,
          ruby_source_checksum:      have_attributes(hexdigest: "abcdefghijklmnopqrstuvwxyz"),
          caveats:                   "example caveat string\n#{Dir.home}\n#{HOMEBREW_PREFIX}",
        )
      end

      it "preserves JSONC source paths from the API" do
        allow(Homebrew::API::Formula).to receive(:all_formulae)
          .and_return formula_json_contents("ruby_source_path" => "Formula/t/#{formula_name}.jsonc")
        path = CoreTap.instance.formula_dir/"t/#{formula_name}.jsonc"
        expect(described_class.factory(formula_name)).to have_attributes(path:, tap_path: path)
      end

      it "loads the bottle for a formula without a head spec" do
        expect(api_formula.bottle_specification.tag?(Utils::Bottles.tag)).to be(true)
      end

      it "loads dependencies and build requirements for the current platform", :aggregate_failures do
        formula = api_formula
        expect(formula.declared_deps.count).to eq(6)
        expect(formula.deps.count).to eq(OS.mac? ? 5 : 6)
        expect(formula.requirements).to contain_exactly(
          an_instance_of(XcodeRequirement).and(have_attributes(version: "1.0", tags: [:build])),
        )
      end

      it "loads conflicts and linking instructions", :aggregate_failures do
        formula = api_formula
        expect(formula.keg_only_reason.reason).to eq(:provided_by_macos)
        expect(formula.conflicts).to include(have_attributes(name: "conflicting_formula", reason: "it does"))
        expect(formula.class.link_overwrite_paths).to include("bin/abc")
      end

      it "loads service commands and platform-specific names", :aggregate_failures do
        formula = api_formula
        expect(formula).to be_a_service.and have_attributes(
          plist_name:   "custom.launchd.name",
          service_name: "custom.systemd.name",
        )
        expect(formula.service).to have_attributes(
          command:     ["#{HOMEBREW_PREFIX}/opt/formula_name/bin/beanstalkd", "test"],
          run_type:    :immediate,
          working_dir: Dir.home,
        )
      end

      it "cannot build an abstract formula from source" do
        expect { api_formula.install }.to raise_error("Cannot build from source from abstract formula.")
      end

      it "loads local patch checksums from the API" do
        allow(Homebrew::API::Formula).to receive(:all_formulae)
          .and_return formula_json_contents("local_patch_checksums" => { "Patches/foo.diff" => TEST_SHA256 })

        expect(described_class.factory(formula_name).local_patch_checksums)
          .to eq("Patches/foo.diff" => TEST_SHA256)
      end

      it "returns a Formula with a compatibility_version" do
        allow(Homebrew::API::Formula).to receive(:all_formulae)
          .and_return formula_json_contents("compatibility_version" => 2)

        expect(described_class.factory(formula_name).compatibility_version).to eq 2
      end

      it "returns a Formula with no_linkage dependencies" do
        allow(Homebrew::API::Formula).to receive(:all_formulae)
          .and_return formula_json_contents("no_linkage_dependencies" => ["dep"])

        formula = described_class.factory(formula_name)
        expect(formula.deps.find { |dep| dep.name == "dep" }).to be_no_linkage
      end

      it "returns a Formula with no_linkage uses_from_macos dependencies" do
        allow(Homebrew::API::Formula).to receive(:all_formulae)
          .and_return formula_json_contents("uses_from_macos" => [{ "uses_from_macos_dep" => "no_linkage" }])

        formula = described_class.factory(formula_name)
        expect(formula.declared_deps.find { |dep| dep.name == "uses_from_macos_dep" }).to be_no_linkage
      end

      it "returns a Formula with no_linkage dependencies from variations" do
        no_linkage_variations_json = {
          "variations" => {
            Homebrew::SimulateSystem.current_tag.to_s => {
              "no_linkage_dependencies" => ["dep"],
            },
          },
        }
        allow(Homebrew::API::Formula).to receive(:all_formulae)
          .and_return formula_json_contents(no_linkage_variations_json)

        formula = described_class.factory(formula_name)
        expect(formula.deps.find { |dep| dep.name == "dep" }).to be_no_linkage
      end

      it "loads patches from API JSON" do
        allow(Homebrew::API::Formula).to receive(:all_formulae).and_return formula_json_contents(
          "patches" => [
            {
              "strip"    => "p1",
              "url"      => "https://example.com/test.patch",
              "sha256"   => TEST_SHA256,
              "resolves" => [
                { "type" => "security", "id" => "CVE-2024-1234" },
                { "type" => "defect", "id" => "https://github.com/foo/bar/issues/1" },
              ],
            },
          ],
        )

        formula = described_class.factory(formula_name)

        expect(formula.patchlist.first).to be_a(ExternalPatch).and have_attributes(resolves: [
          "CVE-2024-1234",
          "https://github.com/foo/bar/issues/1",
        ])
      end

      it "returns a future-disabled Formula when given a name", :aggregate_failures do
        disable_future_json = {
          "deprecated"                      => true,
          "deprecation_date"                => nil,
          "deprecation_reason"              => "requires something else",
          "deprecation_replacement_formula" => "foo",
          "deprecation_replacement_cask"    => nil,
          "deprecate_args"                  => nil,
          "disabled"                        => false,
          "disable_date"                    => future_date.to_s,
          "disable_reason"                  => nil,
          "disable_replacement_formula"     => nil,
          "disable_replacement_cask"        => nil,
          "disable_args"                    => {
            date:                future_date.to_s,
            because:             "requires something else",
            replacement_formula: "foo",
          },
        }
        allow(Homebrew::API::Formula).to receive(:all_formulae).and_return formula_json_contents(disable_future_json)

        formula = described_class.factory(formula_name)
        expect(formula).to be_a(Formula).and have_attributes(
          deprecated?:                     true,
          deprecation_date:                nil,
          deprecation_reason:              "requires something else",
          deprecation_replacement_formula: "foo",
          deprecation_replacement_cask:    nil,
          disabled?:                       false,
          disable_date:                    future_date,
          disable_reason:                  nil,
          disable_replacement_formula:     nil,
          disable_replacement_cask:        nil,
        )
        expect { formula.install }.to raise_error("Cannot build from source from abstract formula.")
      end
    end

    context "with the API without source Ruby" do
      include_context "with the API"

      before do
        step = { "type" => "warn", "message" => "loaded from internal API" }
        allow(Homebrew::API::Formula).to receive(:all_formulae)
          .and_return formula_json_contents("post_install_steps" => [step])
      end

      it "runs post-install steps loaded from the internal API", :aggregate_failures do
        expect(Homebrew::API::Formula).not_to receive(:source_download_formula)

        formula = described_class.factory(formula_name)
        runner = Homebrew::InstallSteps::Runner.new(context: formula)
        expect(runner).to receive(:opoo).with("loaded from internal API")

        runner.run(formula.post_install_steps)
      end
    end

    context "with the API when given a name" do
      include_context "with the API"

      let(:test_formula) { described_class.factory(formula_name) }

      before do
        deprecate_json = {
          "deprecated"                      => true,
          "deprecation_date"                => "2022-06-15",
          "deprecation_reason"              => "repo_archived",
          "deprecation_replacement_formula" => nil,
          "deprecation_replacement_cask"    => nil,
          "deprecate_args"                  => { date: "2022-06-15", because: :repo_archived },
        }
        allow(Homebrew::API::Formula).to receive(:all_formulae).and_return formula_json_contents(deprecate_json)
      end

      it "returns a deprecated Formula", :aggregate_failures do
        expect(test_formula).to be_a(Formula)
        expect(test_formula.deprecated?).to be true
        expect(test_formula.deprecation_date).to eq(Date.parse("2022-06-15"))
        expect(test_formula.deprecation_reason).to eq :repo_archived
        expect { test_formula.install }.to raise_error("Cannot build from source from abstract formula.")
      end
    end

    context "with the API and the name of a disabled formula" do
      include_context "with the API"

      let(:test_formula) { described_class.factory(formula_name) }

      before do
        disable_json = {
          "disabled"                    => true,
          "disable_date"                => "2022-06-15",
          "disable_reason"              => "requires something else",
          "disable_replacement_formula" => nil,
          "disable_replacement_cask"    => nil,
          "disable_args"                => { date: "2022-06-15", because: "requires something else" },
        }
        allow(Homebrew::API::Formula).to receive(:all_formulae).and_return formula_json_contents(disable_json)
      end

      it "returns a disabled Formula", :aggregate_failures do
        expect(test_formula).to be_a(Formula)
        expect(test_formula.disabled?).to be true
        expect(test_formula.disable_date).to eq(Date.parse("2022-06-15"))
        expect(test_formula.disable_reason).to eq("requires something else")
        expect { test_formula.install }.to raise_error("Cannot build from source from abstract formula.")
      end
    end

    context "with the API and a future deprecation date" do
      include_context "with the API"

      let(:loaded_formula) do
        deprecate_future_json = {
          "deprecated"                      => true,
          "deprecation_date"                => future_date.to_s,
          "deprecation_reason"              => nil,
          "deprecation_replacement_formula" => nil,
          "deprecation_replacement_cask"    => nil,
          "deprecate_args"                  => {
            date:             future_date.to_s,
            because:          :repo_archived,
            replacement_cask: "bar",
          },
        }
        contents = formula_json_contents(deprecate_future_json)
        allow(Homebrew::API::Formula).to receive(:all_formulae).and_return contents

        described_class.factory(formula_name)
      end

      it "returns a formula that is not deprecated yet", :aggregate_failures do
        expect(loaded_formula).to be_a(Formula)
        expect(loaded_formula).to have_attributes({
          deprecated?:                     false,
          deprecation_date:                future_date,
          deprecation_reason:              nil,
          deprecation_replacement_formula: nil,
          deprecation_replacement_cask:    nil,
        })
        expect { loaded_formula.install }.to raise_error("Cannot build from source from abstract formula.")
      end
    end

    context "with the API and the name of a formula with variations" do
      include_context "with the API"

      let(:test_formula) { described_class.factory(formula_name) }

      before do
        variations_json = {
          "variations" => {
            Utils::Bottles.tag.to_s => {
              "dependencies" => ["dep", "variations_dep"],
            },
          },
        }
        allow(Homebrew::API::Formula).to receive(:all_formulae).and_return formula_json_contents(variations_json)
      end

      it "returns the Formula with variations", :aggregate_failures, :needs_macos do
        expect(test_formula).to be_a(Formula)
        expect(test_formula.declared_deps.count).to eq 7
        expect(test_formula.deps.count).to eq 6
        expect(test_formula.deps.map(&:name).include?("variations_dep")).to be true
        expect(test_formula.deps.map(&:name).include?("uses_from_macos_dep")).to be false
      end
    end

    context "with the API without duplicated deps and uses_from_macos with variations on Linux" do
      include_context "with the API"

      before do
        allow(Homebrew::API::Formula)
          .to receive(:all_formulae).and_return formula_json_contents(linux_variations_json)
      end

      it "returns a Formula",
         :aggregate_failures, :needs_linux do
        formula = described_class.factory(formula_name)
        expect(formula).to be_a(Formula)
        expect(formula.declared_deps.count).to eq 6
        expect(formula.deps.count).to eq 6
        expect(formula.deps.map(&:name).include?("uses_from_macos_dep")).to be true
      end
    end

    context "with the API and the correct uses_from_macos dep on older macOS" do
      include_context "with the API"

      before do
        older_macos_variations_json = {
          "variations" => {
            Utils::Bottles.tag.to_s => {
              "dependencies" => ["uses_from_macos_dep"],
            },
          },
        }
        allow(Homebrew::API::Formula)
          .to receive(:all_formulae).and_return formula_json_contents(older_macos_variations_json)
      end

      it "returns a Formula", :aggregate_failures, :needs_macos do
        formula = described_class.factory(formula_name)
        expect(formula).to be_a(Formula)
        expect(formula.declared_deps.count).to eq 6
        expect(formula.deps.count).to eq 5
        expect(formula.deps.map(&:name).include?("uses_from_macos_dep")).to be true
      end
    end

    context "with core tap migration renames" do
      include_context "with formula API metadata"

      let(:old_formula_name) { "#{formula_name}-old" }
      let(:foo_tap) { Tap.fetch("homebrew", "foo") }

      before do
        allow(Homebrew::API::Formula).to receive(:all_formulae).and_return formula_json_contents
        foo_tap.path.mkpath
        (foo_tap.path/"tap_migrations.json").write <<~JSON
          { "#{old_formula_name}": "homebrew/core/#{formula_name}" }
        JSON
      end

      after do
        FileUtils.rm_rf foo_tap.path
      end

      it "returns the tap migration rename by old formula_name" do
        loader = Formulary::FromNameLoader.try_new(old_formula_name)
        expect(loader).to be_a(Formulary::FromAPILoader).and have_attributes(name: eq(formula_name),
                                                                             path: not_to_exist)
      end

      it "returns the tap migration rename by old full name" do
        loader = Formulary::FromTapLoader.try_new("#{foo_tap}/#{old_formula_name}")
        expect(loader).to be_a(Formulary::FromAPILoader).and have_attributes(name: eq(formula_name),
                                                                             path: not_to_exist)
      end
    end

    context "when passed a URL" do
      it "raises an error when given an https URL" do
        expect do
          described_class.factory("https://brew.sh/foo.rb")
        end.to raise_error(FormulaUnavailableError)
      end

      it "raises an error when given a bottle URL" do
        expect do
          described_class.factory("https://brew.sh/foo-1.0.arm64_big_sur.bottle.tar.gz")
        end.to raise_error(FormulaUnavailableError)
      end

      it "raises an error when given an ftp URL" do
        expect do
          described_class.factory("ftp://brew.sh/foo.rb")
        end.to raise_error(FormulaUnavailableError)
      end

      it "raises an error when given an sftp URL" do
        expect do
          described_class.factory("sftp://brew.sh/foo.rb")
        end.to raise_error(FormulaUnavailableError)
      end

      it "raises an error when given a file URL" do
        expect do
          described_class.factory("file://#{TEST_FIXTURE_DIR}/testball.rb")
        end.to raise_error(FormulaUnavailableError)
      end
    end

    context "when passed ref with spaces" do
      it "raises a FormulaUnavailableError error" do
        expect do
          described_class.factory("foo bar")
        end.to raise_error(FormulaUnavailableError)
      end
    end
  end

  specify "::from_contents" do
    expect(described_class.from_contents(formula_name, formula_path, formula_content)).to be_a(Formula)
  end

  describe "::resolve_from_path", :no_api do
    before do
      prefix = HOMEBREW_CELLAR/formula_name/"0.1"
      prefix.mkpath
      tab = Tab.empty
      tab.tabfile = prefix/AbstractTab::FILENAME
      tab.source["spec"] = "head"
      tab.write
      formula_path.dirname.mkpath
    end

    it "activates the head spec recorded in an installed receipt" do
      formula_path.write <<~RUBY
        class #{described_class.class_s(formula_name)} < Formula
          url "https://brew.sh/#{formula_name}-0.1.tar.gz"
          head "https://brew.sh/#{formula_name}.git"
        end
      RUBY

      expect(described_class.resolve_from_path(formula_path).active_spec_sym).to eq(:head)
    end

    it "keeps the stable spec when the receipt's head spec is unavailable" do
      formula_path.write formula_content

      expect(described_class.resolve_from_path(formula_path).active_spec_sym).to eq(:stable)
    end
  end

  describe "::to_rack" do
    alias_matcher :exist, :be_exist

    def rack_path = HOMEBREW_CELLAR/formula_name

    context "when the Rack does not exist" do
      it "returns the Rack" do
        expect(described_class.to_rack(formula_name)).to eq(rack_path)
      end
    end

    context "when the Rack exists" do
      before do
        rack_path.mkpath
      end

      it "returns the Rack" do
        expect(described_class.to_rack(formula_name)).to eq(rack_path)
      end
    end

    context "when the Formula has an alias", :no_api do
      let(:alias_rack_path) { HOMEBREW_CELLAR/"testball-alias" }
      let(:later_alias_rack_path) { HOMEBREW_CELLAR/"testball-alias-later" }

      def install_keg(rack, version: "0.1", tap: CoreTap.instance)
        keg_path = rack/version
        keg_path.mkpath
        tab = Tab.empty
        tab.tabfile = keg_path/AbstractTab::FILENAME
        tab.tap = tap
        tab.write
      end

      before do
        formula_path.dirname.mkpath
        formula_path.write formula_content
        CoreTap.instance.alias_dir.mkpath
        FileUtils.ln_s formula_path, CoreTap.instance.alias_dir/"testball-alias"
        FileUtils.ln_s formula_path, CoreTap.instance.alias_dir/"testball-alias-later"
      end

      it "returns the Rack of the alias when only that Rack exists" do
        install_keg(alias_rack_path)

        expect(described_class.to_rack(formula_name)).to eq(alias_rack_path)
      end

      it "finds a non-symlink alias after an earlier symlinked alias" do
        install_keg(later_alias_rack_path)
        alias_rack_path.make_relative_symlink(later_alias_rack_path)

        expect(described_class.to_rack(formula_name)).to eq(later_alias_rack_path)
      end

      it "does not choose between multiple same-tap alias racks" do
        install_keg(alias_rack_path)
        install_keg(later_alias_rack_path)

        expect(described_class.to_rack(formula_name)).to eq(rack_path)
      end

      it "ignores a Rack of the alias with any keg from another tap" do
        install_keg(alias_rack_path)
        install_keg(alias_rack_path, version: "0.2", tap: Tap.fetch("homebrew", "other"))

        expect(described_class.to_rack(formula_name)).to eq(rack_path)
      end

      it "ignores a Rack of the alias that links to another Formula's Rack" do
        other_rack_path = HOMEBREW_CELLAR/"testball-renamed"
        install_keg(other_rack_path)
        alias_rack_path.make_relative_symlink(other_rack_path)

        expect(described_class.to_rack(formula_name)).to eq(rack_path)
      end
    end

    it "raises an error if the Formula is not available" do
      expect do
        described_class.to_rack("a/b/#{formula_name}")
      end.to raise_error(TapFormulaUnavailableError)
    end

    context "with an installed rack from an untrusted tap" do
      let(:tap) { Tap.fetch("untrustedrack", "foo") }

      let(:eval_marker) { mktmpdir/"evaluated" }

      before do
        formula_path = tap.formula_dir/"#{formula_name}.rb"
        formula_path.dirname.mkpath
        formula_path.write <<~RUBY
          class #{described_class.class_s(formula_name)} < Formula
            url "https://brew.sh/#{formula_name}-1.0.tar.gz"
            File.write("#{eval_marker}", "evaluated")
          end
        RUBY
        rack_path.mkpath
        ENV["HOMEBREW_USER_CONFIG_HOME"] = mktmpdir.to_s
      end

      after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"untrustedrack" }

      it "locates an installed Rack from an untrusted tap without evaluating its formula" do
        expect([described_class.to_rack("#{tap.name}/#{formula_name}"), eval_marker])
          .to match([eq(rack_path), not_to_exist])
      end
    end
  end

  describe "::core_path" do
    it "returns the path to a Formula in the core tap" do
      name = "foo-bar"
      expect(described_class.core_path(name))
        .to eq(Pathname.new("#{HOMEBREW_LIBRARY}/Taps/homebrew/homebrew-core/Formula/#{name}.rb"))
    end

    it "returns the sharded path directly for API-known formulae" do
      ENV.delete("HOMEBREW_NO_INSTALL_FROM_API")
      name = "foo-bar"
      allow(Homebrew::API::Internal).to receive(:formula_hashes_cached?).and_return(true)
      allow(Homebrew::API).to receive(:formula_name?).with(name).and_return(true)
      expect(described_class.core_path(name))
        .to eq(Pathname.new("#{HOMEBREW_LIBRARY}/Taps/homebrew/homebrew-core/Formula/f/#{name}.rb"))
    end
  end

  describe "::replace_placeholders" do
    it "replaces the prefix, Cellar and home directory placeholders" do
      placeholders = [HOMEBREW_PREFIX_PLACEHOLDER, HOMEBREW_CELLAR_PLACEHOLDER, HOMEBREW_HOME_PLACEHOLDER]

      expect(described_class.replace_placeholders(placeholders.join(":")))
        .to eq("#{HOMEBREW_PREFIX}:#{HOMEBREW_CELLAR}:#{Dir.home}")
    end
  end

  describe "::keg_only?", :no_api do
    it "is false for a rack whose formula is unavailable" do
      rack = HOMEBREW_CELLAR/"removed-formula"
      (rack/"1.0").mkpath

      expect(described_class.keg_only?(rack)).to be(false)
    end
  end

  describe "FromBottleLoader.try_new" do
    it "returns a loader for an existing bottle file" do
      expect(described_class::FromBottleLoader.try_new(bottle))
        .to be_a(described_class::FromBottleLoader).and have_attributes(name: formula_name)
    end

    it "returns nothing for anything that is not an existing bottle file", :aggregate_failures do
      expect(described_class::FromBottleLoader.try_new(formula_name)).to be_nil
      expect(described_class::FromBottleLoader.try_new("#{mktmpdir}/missing-0.1.all.bottle.tar.gz")).to be_nil
    end
  end

  describe "deprecated loader entry points" do
    def source_loading_replacement = "Formulary.from_path for internal source loading"

    it "no longer find formulae through `try_new` and name their replacements", :aggregate_failures do
      {
        described_class::FromPathLoader => "Formulary.from_path",
        described_class::NullLoader     => "Formulary::NullLoader.new",
        described_class::FromURILoader  => source_loading_replacement,
      }.each do |loader, replacement|
        expect(described_class).to receive(:odeprecated).with("#{loader}.try_new", replacement)

        expect(loader.try_new(formula_name)).to be_nil
      end
    end

    it "no longer load formulae from URLs", :aggregate_failures do
      expect(described_class).to receive(:odeprecated).with("Formulary::FromURILoader.new",
                                                            source_loading_replacement)

      expect { described_class::FromURILoader.new("https://brew.sh/#{formula_name}.rb") }
        .to raise_error(FormulaUnavailableError, %r{https://brew\.sh/#{formula_name}\.rb})
    end

    it "no longer load formulae from the cache", :aggregate_failures do
      expect(described_class).to receive(:odeprecated).with("Formulary::FromCacheLoader.new",
                                                            source_loading_replacement)

      expect { described_class::FromCacheLoader.new(formula_name, formula_path) }
        .to raise_error(FormulaUnavailableError, /#{formula_name}/)
    end
  end

  describe "::loader_for" do
    it "does not select formulae from the download cache by name" do
      stub_const("HOMEBREW_CACHE_FORMULA", HOMEBREW_CACHE/"Formula")
      HOMEBREW_CACHE_FORMULA.mkpath
      (HOMEBREW_CACHE_FORMULA/"cached-only.rb").write("# cache data")

      expect(described_class.loader_for("cached-only")).to be_a(described_class::NullLoader)
    end

    context "when given a relative path with two slashes" do
      it "returns a `NullLoader`" do
        mktmpdir.cd do
          FileUtils.mkdir "Formula"
          FileUtils.touch "Formula/gcc.rb"
          expect(described_class.loader_for("./Formula/gcc.rb")).to be_a Formulary::NullLoader
        end
      end
    end

    context "when given a tapped name" do
      it "returns a `FromTapLoader`", :no_api do
        expect(described_class.loader_for("homebrew/core/gcc")).to be_a Formulary::FromTapLoader
      end
    end
  end

  describe "::loader_for for migrated formulae without the API", :no_api do
    def token = "foo"
    let(:old_tap) { CoreTap.instance }
    let(:new_tap) { CoreCaskTap.instance }

    before do
      tap_migrations = {
        token => new_tap.name,
      }
      old_tap.path.mkpath
      new_tap.path.mkpath
      (old_tap.path/"tap_migrations.json").write tap_migrations.to_json
      old_tap.clear_cache
    end

    context "to a cask in the default tap" do
      let(:old_tap) { CoreTap.instance }
      let(:new_tap) { CoreCaskTap.instance }

      before do
        new_tap.cask_dir.mkpath
        FileUtils.touch(new_tap.cask_dir/"#{token}.rb")
      end

      it "does not warn when loading the short token" do
        expect do
          described_class.loader_for(token)
        end.not_to output.to_stderr
      end
    end

    context "to the default tap" do
      let(:old_tap) { CoreCaskTap.instance }
      let(:new_tap) { CoreTap.instance }

      before do
        new_tap.formula_dir.mkpath
        FileUtils.touch(new_tap.formula_dir/"#{token}.rb")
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
        end.to output(
          a_string_including("Formula #{old_tap}/#{token} was renamed to #{token}.").once,
        ).to_stderr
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

    context "to a cask in a third-party tap" do
      let(:old_tap) { Tap.fetch("another", "foo") }
      let(:new_tap) { Tap.fetch("another", "bar") }

      before do
        new_tap.cask_dir.mkpath
        FileUtils.touch(new_tap.cask_dir/"#{token}.rb")
      end

      after do
        FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"another"
      end

      it "does not warn when loading the short token" do
        expect do
          described_class.loader_for(token)
        end.not_to output.to_stderr
      end
    end

    context "to a third-party tap" do
      let(:old_tap) { Tap.fetch("another", "foo") }
      let(:new_tap) { Tap.fetch("another", "bar") }

      before do
        new_tap.formula_dir.mkpath
        FileUtils.touch(new_tap.formula_dir/"#{token}.rb")
      end

      after do
        FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"another"
      end

      # FIXME
      # It would be preferable not to print a warning when installing with the short token
      it "warns when loading the short token" do
        expect do
          described_class.loader_for(token)
        end.to output(
          a_string_including("Formula #{old_tap}/#{token} was renamed to #{new_tap}/#{token}.").once,
        ).to_stderr
      end

      it "warns with the canonical token when loading an uppercase short token" do
        expect do
          described_class.loader_for(token.upcase)
        end.to output(
          a_string_including("Formula #{old_tap}/#{token} was renamed to #{new_tap}/#{token}.").once,
        ).to_stderr
      end

      it "does not warn when loading the full token in the new tap" do
        expect do
          described_class.loader_for("#{new_tap}/#{token}")
        end.not_to output.to_stderr
      end

      it "warns when loading the full token in the old tap" do
        expect do
          described_class.loader_for("#{old_tap}/#{token}")
        end.to output(
          a_string_including("Formula #{old_tap}/#{token} was renamed to #{new_tap}/#{token}.").once,
        ).to_stderr
      end
    end
  end
end
