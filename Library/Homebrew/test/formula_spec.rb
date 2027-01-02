# typed: true
# frozen_string_literal: true

require "test/support/fixtures/testball"
require "formula"
require "language/node"
require "macho"
require "system_config"

PHASES = [:build, :postinstall, :test].freeze

# These tests need to duplicate methods.
RSpec.describe Formula do
  alias_matcher :follow_installed_alias, :be_follow_installed_alias
  alias_matcher :have_any_version_installed, :be_any_version_installed
  alias_matcher :need_migration, :be_migration_needed

  alias_matcher :have_changed_installed_alias_target, :be_installed_alias_target_changed
  alias_matcher :supersede_an_installed_formula, :be_supersedes_an_installed_formula
  alias_matcher :have_changed_alias, :be_alias_changed

  alias_matcher :have_option_defined, :be_option_defined
  alias_matcher :have_fetch_defined, :be_fetch_defined
  alias_matcher :have_post_install_defined, :be_post_install_defined
  alias_matcher :have_test_defined, :be_test_defined
  alias_matcher :pour_bottle, :be_pour_bottle

  before(:each, :build_environment) do
    stub_const("ENV", ENV.to_hash.extend(EnvActivation))
    ENV.activate_extensions!
  end

  it "infers the tap from the formula path without looking up a core formula" do
    allow(Formulary).to receive(:core_path).and_raise("unexpected core formula lookup")
    tap = Tap.fetch("user/repo")
    paths = [CoreTap.instance.new_formula_path("testball"), tap.new_formula_path("testball"), fixture("testball.rb")]

    expect(paths.map { |path| Testball.new("testball", path).tap }).to eq([CoreTap.instance, tap, nil])
  end

  it "yields the resource staging context to the build in #brew" do
    Testball.new.brew { |_, staging| expect(staging).to be_a(ResourceStageContext) }
  end

  describe "#enqueue_resources_and_patches" do
    let(:f) do
      formula do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/foo-1.0.tar.gz"

        resource "build" do
          url "https://brew.sh/build-1.0.tar.gz"
        end

        resource "fixture", :test do
          url "https://brew.sh/fixture-1.0.tar.gz"

          patch do
            url "https://brew.sh/fixture.patch"
          end
        end

        patch do
          url "https://brew.sh/build.patch"
        end
      end
    end
    let(:download_queue) { instance_double(Homebrew::DownloadQueue) }
    let(:downloads) { [] }

    before do
      allow(download_queue).to receive(:enqueue) { |download| downloads << download }
    end

    it "excludes test-only resources from source downloads" do
      f.enqueue_resources_and_patches(download_queue:)

      expect(downloads).to eq([f.resource("build"), f.patchlist.fetch(0).resource])
    end

    it "downloads only test resources and their patches for tests" do
      f.enqueue_resources_and_patches(download_queue:, test: true)

      expect(downloads).to eq([f.resource("fixture"), f.resource("fixture").patches.fetch(0).resource])
    end
  end

  describe "#run_test" do
    let(:f) { Testball.new }
    let(:testpath) { mktmpdir }

    it "provides a fallback git identity" do
      email = +""
      allow(f).to receive(:test) { email.replace(Utils.safe_popen_read("git", "config", "user.email").chomp) }

      f.run_test

      expect(email).to eq("brew@example.com")
    end

    it "points git at a global config inside the test directory" do
      expect(f.test_sandbox_env(testpath)).to include(GIT_CONFIG_GLOBAL: (testpath/".gitconfig").to_s)
    end

    it "uses the test directory supplied by the parent" do
      ENV["HOMEBREW_TEST_PATH"] = testpath.to_s
      observed = []
      allow(f).to receive(:test) do
        observed.push(f.testpath, Pathname.pwd, Pathname(Dir.home), ENV.fetch("HOMEBREW_TEST_PATH", nil))
      end

      f.run_test

      expect(observed).to eq([testpath, testpath, testpath, nil])
    end

    it "preserves an environment-supplied directory and its contents" do
      ENV["HOMEBREW_TEST_PATH"] = testpath.to_s
      (testpath/"existing").write("keep")
      allow(f).to receive(:test)

      f.run_test

      expect(testpath/"existing").to exist
    end

    it "preserves an environment-supplied directory when the test fails", :aggregate_failures do
      ENV["HOMEBREW_TEST_PATH"] = testpath.to_s
      (testpath/"existing").write("keep")
      allow(f).to receive(:test).and_raise("test failed")

      expect { f.run_test }.to raise_error("test failed")
      expect(testpath/"existing").to exist
    end

    it "preserves an environment-supplied directory when entering it fails", :aggregate_failures do
      ENV["HOMEBREW_TEST_PATH"] = testpath.to_s
      (testpath/"existing").write("keep")
      allow(Dir).to receive(:chdir).and_call_original
      allow(Dir).to receive(:chdir).with(testpath).and_raise(Errno::EACCES)

      expect { f.run_test }.to raise_error(Errno::EACCES).and output("").to_stdout
      expect(testpath/"existing").to exist
    end

    it "retains a generated test directory when requested" do
      ENV.delete("HOMEBREW_TEST_PATH")
      generated_testpath = T.let(nil, T.nilable(Pathname))
      allow(f).to receive(:test) { generated_testpath = f.testpath }

      f.run_test(keep_tmp: true)

      expect(generated_testpath).to exist
    ensure
      FileUtils.rm_rf(generated_testpath) if generated_testpath
    end
  end

  describe "::new" do
    let(:klass) do
      Class.new(described_class) do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/foo-1.0.tar.gz"
      end
    end
    let(:path) { Formulary.core_path(name) }
    let(:f) { klass.new(name, path, :stable) }
    let(:f_alias) { klass.new(name, path, :stable, alias_path: CoreTap.instance.alias_dir/alias_name) }

    def name = "formula_name"
    def alias_name = "baz@1"

    specify "formula instantiation" do
      expect(f).to have_attributes(
        name:, specified_name: name, full_name: name, full_specified_name: name,
        path:, specified_path: path, alias_path: nil, alias_name: nil, full_alias_name: nil
      )
    end

    specify "formula instantiation with alias" do
      alias_path = CoreTap.instance.alias_dir/alias_name
      expect(f_alias).to have_attributes(
        name:, full_name: name, path:, alias_path:, alias_name:, specified_name: alias_name,
        specified_path: alias_path, full_alias_name: alias_name, full_specified_name: alias_name
      )
    end

    test_each([:build, :test, :postinstall]) do |phase|
      it "allows network access during #{phase} with or without an alias" do
        expect([f, f_alias].map { |formula| formula.network_access_allowed?(phase) }).to eq([true, true])
      end
    end

    it "requires constructor arguments" do
      expect { klass.new }.to raise_error(ArgumentError)
    end

    specify "formula instantiation without a subclass" do
      expect { described_class.new(name, path, :stable) }
        .to raise_error(RuntimeError, "Do not call `Formula.new' directly without a subclass.")
    end

    context "when in a Tap" do
      let(:tap) { Tap.fetch("foo", "bar") }
      let(:path) { tap.path/"Formula/#{name}.rb" }

      def full_name = "#{tap.user}/#{tap.repository}/#{name}"

      specify "formula instantiation", :aggregate_failures do
        expect(f).to have_attributes({
          name:                name,
          specified_name:      name,
          full_name:           full_name,
          full_specified_name: full_name,
          path:                path,
          alias_path:          nil,
          alias_name:          nil,
          full_alias_name:     nil,
          specified_path:      path,
        })
        expect { klass.new }.to raise_error(ArgumentError)
      end

      specify "formula instantiation with alias", :aggregate_failures do
        full_alias_name = "#{tap.user}/#{tap.repository}/#{alias_name}"
        expect(f_alias).to have_attributes({
          name:                name,
          full_name:           full_name,
          path:                path,
          alias_path:          CoreTap.instance.alias_dir/alias_name,
          alias_name:          alias_name,
          specified_name:      alias_name,
          specified_path:      Pathname(CoreTap.instance.alias_dir/alias_name),
          full_alias_name:     full_alias_name,
          full_specified_name: full_alias_name,
        })
        expect { klass.new }.to raise_error(ArgumentError)
      end
    end
  end

  describe "#follow_installed_alias?" do
    let(:f) do
      formula(url: "foo-1.0")
    end

    it "returns true by default" do
      expect(f).to follow_installed_alias
    end

    it "can be set to true" do
      f.follow_installed_alias = true
      expect(f).to follow_installed_alias
    end

    it "can be set to false" do
      f.follow_installed_alias = false
      expect(f).not_to follow_installed_alias
    end
  end

  describe "#versioned_formula?" do
    let(:f) do
      formula "foo" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
    end

    let(:f2) do
      formula "foo@2.0" do
        T.bind(self, T.class_of(Formula))
        url "foo-2.0"
      end
    end

    specify do
      expect([f2.versioned_formula?, f.versioned_formula?]).to match([be(true), be(false)])
    end
  end

  describe ".python_major_minor_version" do
    it "delegates to Language::Python.major_minor_version", :aggregate_failures do
      version = instance_double(Version, "version")
      expect(Language::Python).to receive(:major_minor_version).with("python3").and_return(version)

      expect(described_class.python_major_minor_version("python3")).to be(version)
    end
  end

  describe "#deps" do
    let(:f) do
      formula "dependency-lookup" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        depends_on "postgresql-client"
        depends_on "postgresql@17" => :build
        depends_on "postgresql" => :test
        depends_on "user/tap/postgresql@18"
        depends_on "ffmpeg@7"
        depends_on "ffmpeg-full"
        depends_on "ffmpeg@7-full"
      end
    end

    it "returns all direct dependencies when no name is given" do
      expect(f.deps).to eq(f.active_spec.deps)
    end

    it "finds direct dependencies by base name in declaration order" do
      expect(f.deps("postgresql").map(&:name))
        .to eq ["postgresql@17", "postgresql", "user/tap/postgresql@18"]
    end

    it "can limit matches to a tap" do
      expect(f.deps("user/tap/postgresql").map(&:name)).to eq ["user/tap/postgresql@18"]
    end

    it "finds both unversioned and versioned full formulae" do
      expect(f.deps("ffmpeg-full").map(&:name)).to eq ["ffmpeg-full", "ffmpeg@7-full"]
    end

    it "accepts a regular expression" do
      expect(f.deps(/\Apostgresql@\d+\z/).map(&:name)).to eq ["postgresql@17", "user/tap/postgresql@18"]
    end

    it "keeps dependency tag filters available on filtered dependencies" do
      expect(f.deps("postgresql").build.map(&:name)).to eq ["postgresql@17"]
    end

    it "returns an empty collection when no dependency matches" do
      expect(f.deps("sqlite")).to be_empty
    end
  end

  describe "#dep" do
    let(:f) do
      formula "dependency-lookup" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        depends_on "openssl@4" => :build
        depends_on "openssl@4" => :test
        depends_on "python@3.14"
        depends_on "python@3.15"
      end
    end

    it "returns the dependency when its name is declared with separate tags" do
      expect(f.dep("openssl").name).to eq("openssl@4")
    end

    it "raises a descriptive error when no dependency matches" do
      expect { f.dep("llvm") }
        .to raise_error(RuntimeError,
                        '`dependency-lookup` must declare exactly one dependency matching "llvm"; found none.')
    end

    it "raises a descriptive error when distinct dependency names match" do
      expect { f.dep("python") }
        .to raise_error(RuntimeError, '`dependency-lookup` must declare exactly one dependency matching "python"; ' \
                                      "found python@3.14, python@3.15.")
    end
  end

  describe "#python3_interpreters" do
    it "returns one libexec interpreter path for each direct versioned Python 3 dependency" do
      f = formula "multiple-python-interpreters" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        depends_on "python"
        depends_on "python@3.14" => :build
        depends_on "python@3.14" => :test
        depends_on "user/tap/python@3.13" => [:build, :test]
      end

      expect(f.python3_interpreters).to eq [
        HOMEBREW_PREFIX/"opt/python@3.14/libexec/bin/python",
        HOMEBREW_PREFIX/"opt/python@3.13/libexec/bin/python",
      ]
    end
  end

  describe "#python3" do
    context "for a direct Python dependency" do
      let(:f) do
        formula "python-runtime-dependent" do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          depends_on "python@3.14"
        end
      end

      it "returns the stable executable" do
        expect(f.python3).to eq HOMEBREW_PREFIX/"opt/python@3.14/bin/python3.14"
      end
    end

    describe "executable lookup" do
      let(:f) do
        formula "memoized-python-dependent" do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          depends_on "python@3.14"
        end
      end

      it "memoises the executable" do
        expect(f.python3).to equal(f.python3)
      end
    end

    context "when the active spec changes" do
      let(:f) do
        formula "python-stable-and-head-dependent" do
          T.bind(self, T.class_of(Formula))
          stable do
            url "foo-1.0"
            depends_on "python@3.13"
          end
          head do
            url "foo.git"
            depends_on "python@3.14"
          end
        end
      end

      it "clears the memoised executable" do
        f.python3
        f.active_spec = :head

        expect(f.python3).to eq HOMEBREW_PREFIX/"opt/python@3.14/bin/python3.14"
      end
    end

    context "with build and test dependencies" do
      let(:f) do
        formula "python-build-test-dependent" do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          depends_on "python@3.13" => [:build, :test]
        end
      end

      it "includes both kinds of dependency" do
        expect(f.python3).to eq HOMEBREW_PREFIX/"opt/python@3.13/bin/python3.13"
      end
    end

    context "with separate tags" do
      let(:f) do
        formula "python-split-tags" do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          depends_on "python@3.14" => :build
          depends_on "python@3.14" => :test
        end
      end

      it "de-duplicates the same Python dependency declared" do
        expect(f.python3).to eq HOMEBREW_PREFIX/"opt/python@3.14/bin/python3.14"
      end
    end

    context "without a direct versioned Python 3 dependency" do
      let(:f) do
        formula "unversioned-python" do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          depends_on "python"
          depends_on "boost-python3"
        end
      end

      it "fails the check" do
        expect { f.python3 }
          .to raise_error(RuntimeError,
                          "`unversioned-python` must have exactly one `python@3.x` dependency to use `python3`; " \
                          "found none.")
      end
    end

    context "with multiple direct Python dependencies" do
      let(:f) do
        formula "multiple-python-dependencies" do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          depends_on "python@3.13" => [:build, :test]
          depends_on "python@3.14" => [:build, :test]
        end
      end

      it "fails the check" do
        expect { f.python3 }
          .to raise_error(RuntimeError,
                          "`multiple-python-dependencies` must have exactly one `python@3.x` dependency to use " \
                          "`python3`; found python@3.13, python@3.14.")
      end
    end
  end

  describe "#versioned_formulae" do
    let(:f) do
      formula "foo" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
    end

    let(:f2) do
      formula "foo@2.0" do
        T.bind(self, T.class_of(Formula))
        url "foo-2.0"
      end
    end

    let(:f_full) do
      formula "foo-full" do
        T.bind(self, T.class_of(Formula))
        url "foo-full-1.0"
      end
    end

    let(:f_full2) do
      formula "foo@2.0-full" do
        T.bind(self, T.class_of(Formula))
        url "foo-full-2.0"
      end
    end

    before do
      # don't try to load/fetch gcc/glibc
      allow(DevelopmentTools).to receive_messages(needs_libc_formula?: false, needs_compiler_formula?: false)

      allow(Formulary).to receive(:load_formula_from_path)
        .with(f2.name, f2.path, flags: [], ignore_errors: false)
        .and_return(f2)
      allow(Formulary).to receive(:factory).with(f2.name).and_return(f2)
      allow(Formulary).to receive(:load_formula_from_path)
        .with(f_full2.name, f_full2.path, flags: [], ignore_errors: false)
        .and_return(f_full2)
      allow(Formulary).to receive(:factory).with(f_full2.name).and_return(f_full2)
      allow(f).to receive(:versioned_formulae_names).and_return([f2.name])
    end

    it "returns array with versioned formulae" do
      FileUtils.touch f.path
      FileUtils.touch f2.path
      expect(f.versioned_formulae).to eq [f2]
    end

    it "returns empty array for non-@-versioned formulae" do
      FileUtils.touch f.path
      FileUtils.touch f2.path
      expect(f2.versioned_formulae).to be_empty
    end

    it "returns versioned full formulae for the matching full formula" do
      allow(f_full).to receive(:tap).and_return(nil)
      FileUtils.touch f_full.path
      FileUtils.touch f_full2.path
      expect(f_full.versioned_formulae).to eq [f_full2]
    end

    it "reports unreadable versioned formulae during metadata queries" do
      error = FormulaUnreadableError.new(f2.name, ArgumentError.new("Unsupported metadata"))
      allow(Formulary).to receive(:factory).with(f2.name).and_raise(error)
      Formulary.with_context(metadata_only: true) do
        expect { f.versioned_formulae }.to output(/foo@.*Unsupported metadata/).to_stderr
      end
    end

    it "skips versioned formulae that are no longer available" do
      allow(f).to receive(:versioned_formulae_names).and_return([f2.name, "foo@3.0"])
      allow(Formulary).to receive(:factory).with("foo@3.0").and_raise(FormulaUnavailableError.new("foo@3.0"))

      expect(f.versioned_formulae).to eq [f2]
    end
  end

  describe "#full_formulae_names" do
    let(:f) do
      formula "foo" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
    end

    let(:f_full) do
      formula "foo-full" do
        T.bind(self, T.class_of(Formula))
        url "foo-full-1.0"
      end
    end

    let(:f_versioned) do
      formula "foo@2.0" do
        T.bind(self, T.class_of(Formula))
        url "foo-2.0"
      end
    end

    let(:f_versioned_full) do
      formula "foo@2.0-full" do
        T.bind(self, T.class_of(Formula))
        url "foo-full-2.0"
      end
    end

    before do
      [f, f_full, f_versioned].each do |formula|
        allow(formula).to receive(:tap).and_return(nil)
        FileUtils.touch formula.path
      end
    end

    it "returns only existing sibling full and non-full names", :aggregate_failures do
      expect(f.full_formulae_names).to eq ["foo-full"]
      expect(f_full.full_formulae_names).to eq ["foo"]
      expect(f_versioned.full_formulae_names).to eq []

      allow(f_versioned_full).to receive(:tap).and_return(nil)
      FileUtils.touch f_versioned_full.path
      f_versioned_with_full = formula("foo@2.0", url: "foo-2.0")
      allow(f_versioned_with_full).to receive(:tap).and_return(nil)
      FileUtils.touch f_versioned_with_full.path

      expect(f_versioned_with_full.full_formulae_names).to eq ["foo@2.0-full"]
    end

    it "finds the sibling among the formulae in the formula's tap" do
      tap = Tap.fetch("homebrew", "foo")
      write_test_file(tap.new_formula_path("bar-full"), "")
      tapped_formula = formula("bar", tap:, url: "bar-1.0")

      expect(tapped_formula.full_formulae_names).to eq ["bar-full"]
    end
  end

  describe "#unversioned_formula_name" do
    let(:f) do
      formula "foo" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
    end

    let(:f_full) do
      formula "foo@2.0-full" do
        T.bind(self, T.class_of(Formula))
        url "foo-full-2.0"
      end
    end

    let(:f_versioned) do
      formula "foo@2.0" do
        T.bind(self, T.class_of(Formula))
        url "foo-2.0"
      end
    end

    it "returns the matching unversioned sibling name", :aggregate_failures do
      expect(f.unversioned_formula_name).to be_nil
      expect(f_versioned.unversioned_formula_name).to eq("foo")
      expect(f_full.unversioned_formula_name).to eq("foo-full")
    end
  end

  describe "#link_overwrite_reason" do
    it "explains why a formula was not linked" do
      f = formula("foo@2.0", url: "foo-2.0")
      other_formula = formula("foo", url: "foo-1.0")
      allow(other_formula).to receive_messages(any_version_installed?: true, linked?: true)
      allow(f).to receive(:link_overwrite_formulae).and_return([other_formula])

      expect(f.link_overwrite_reason).to eq("foo is already linked")
    end

    it "names the installed formulae when none of them is linked" do
      f = formula("foo@2.0", url: "foo-2.0")
      installed_formulae = [formula("foo", url: "foo-1.0"), formula("foo@1.0", url: "foo-1.0")]
      installed_formulae.each do |installed_formula|
        installed_formula.prefix.mkpath
        FileUtils.touch installed_formula.prefix/AbstractTab::FILENAME
      end
      allow(f).to receive(:link_overwrite_formulae).and_return(installed_formulae)

      expect(f.link_overwrite_reason).to eq("foo and foo@1.0 are already installed")
    end
  end

  describe "#link_overwrite_keg_name" do
    let(:f) { formula("foo", url: "foo-1.0") }
    let(:keg_path) { HOMEBREW_CELLAR/"bar/1.0" }
    let(:keg_file) { keg_path/"bin/bar" }

    before do
      # Only files with the same owner as `brew` are treated as created by Homebrew.
      brew_file = mktmpdir/"brew"
      FileUtils.touch brew_file
      stub_const("HOMEBREW_BREW_FILE", brew_file)

      keg_file.dirname.mkpath
      FileUtils.touch keg_file
    end

    it "returns the name of the keg that owns the file when it was installed from a tap" do
      tab = Tab.empty
      tab.tabfile = keg_path/AbstractTab::FILENAME
      tab.tap = "homebrew/core"
      tab.write

      expect(f.link_overwrite_keg_name(keg_file)).to eq("bar")
    end

    it "returns nil for a keg that was not installed from a tap" do
      expect(f.link_overwrite_keg_name(keg_file)).to be_nil
    end

    it "reports files outside any keg and files that no longer exist as missing", :aggregate_failures do
      unowned_file = mktmpdir/"bar"
      FileUtils.touch unowned_file

      expect(f.link_overwrite_keg_name(unowned_file)).to eq(:missing)
      expect(f.link_overwrite_keg_name(keg_path/"bin/deleted")).to eq(:missing)
    end
  end

  describe "#link_overwrite_formulae" do
    it "deduplicates formulae shared by an alias and canonical name" do
      f = formula("foo@2.0", url: "foo-2.0")
      other_formula = formula("foo@1.0", url: "foo-1.0")
      allow(f).to receive(:link_overwrite_formulae_names).and_return(["foo", "foo@1.0"])
      allow(Formulary).to receive(:factory).with("foo").and_return(other_formula)
      allow(Formulary).to receive(:factory).with("foo@1.0").and_return(other_formula)

      expect(f.link_overwrite_formulae).to eq([other_formula])
    end
  end

  describe "#link_overwrite_formulae_names" do
    let(:f) do
      formula "foo" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
    end

    let(:f_full) do
      formula "foo-full" do
        T.bind(self, T.class_of(Formula))
        url "foo-full-1.0"
      end
    end

    let(:f_versioned) do
      formula "foo@2.0" do
        T.bind(self, T.class_of(Formula))
        url "foo-2.0"
      end
    end

    let(:f_versioned_full) do
      formula "foo@2.0-full" do
        T.bind(self, T.class_of(Formula))
        url "foo-full-2.0"
      end
    end

    before do
      [f, f_full, f_versioned, f_versioned_full].each do |formula|
        allow(Formulary).to receive(:load_formula_from_path)
          .with(formula.name, formula.path, flags: [], ignore_errors: false)
          .and_return(formula)
        allow(Formulary).to receive(:factory).with(formula.name).and_return(formula)
        FileUtils.touch formula.path
      end

      allow(f).to receive_messages(versioned_formulae_names: [f_versioned.name], full_formulae_names: [f_full.name])
      allow(f_full).to receive_messages(versioned_formulae_names: [], full_formulae_names: [f.name])
      allow(f_versioned).to receive_messages(versioned_formulae_names: [],
                                             full_formulae_names:      [f_versioned_full.name])
      allow(f_versioned_full).to receive_messages(versioned_formulae_names: [],
                                                  full_formulae_names:      [f_versioned.name])
    end

    it "includes direct full and unversioned siblings while excluding the current formula" do
      expect(f_versioned.link_overwrite_formulae_names)
        .to eq(["foo", f_full.name, f_versioned_full.name])
    end
  end

  describe "#link_overwrite?" do
    let(:versioned_formula) do
      formula "foo@22" do
        T.bind(self, T.class_of(Formula))
        url "foo-22.0"
      end
    end

    let(:related_formula) do
      formula "foo" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
    end

    let(:conflict_file) { HOMEBREW_PREFIX/"lib/formula_spec/node_modules/npm/LICENSE" }

    before do
      allow(versioned_formula).to receive(:link_overwrite_formulae).and_return([related_formula])
      conflict_file.dirname.mkpath
      FileUtils.touch conflict_file
    end

    after do
      FileUtils.rm_f conflict_file
      Utils::Path.rmdir_if_possible(conflict_file.dirname)
      Utils::Path.rmdir_if_possible(conflict_file.dirname.parent)
      Utils::Path.rmdir_if_possible(conflict_file.dirname.parent.parent)
    end

    it "does not allow untracked conflicts for related formula families" do
      expect(versioned_formula.link_overwrite?(conflict_file)).to be false
    end

    it "returns false when the conflict is not Homebrew-managed" do
      allow(versioned_formula).to receive(:link_overwrite_keg_name).and_return(nil)

      expect(versioned_formula.link_overwrite?(HOMEBREW_PREFIX/"bin/foo")).to be false
    end

    it "returns false for ambiguous keg names" do
      allow(versioned_formula).to receive(:link_overwrite_keg_name).and_return("foo")
      ambiguity_loaders = [
        instance_double(Formulary::FormulaLoader, tap: instance_double(Tap, to_s: "homebrew/core")),
        instance_double(Formulary::FormulaLoader, tap: instance_double(Tap, to_s: "homebrew/other")),
      ]
      allow(Formulary).to receive(:factory).with("foo")
                                           .and_raise(TapFormulaAmbiguityError.new("foo", ambiguity_loaders))

      expect(versioned_formula.link_overwrite?(HOMEBREW_PREFIX/"bin/foo")).to be false
    end

    it "returns false for unrelated keg names" do
      unrelated_formula = formula("bar", url: "bar-1.0")
      allow(versioned_formula).to receive(:link_overwrite_keg_name).and_return("bar")
      allow(Formulary).to receive(:factory).with("bar").and_return(unrelated_formula)
      allow(unrelated_formula).to receive(:possible_names).and_return(["baz"])

      expect(versioned_formula.link_overwrite?(HOMEBREW_PREFIX/"bin/bar")).to be false
    end

    it "allows explicit link_overwrite paths" do
      formula_with_explicit_overwrite = formula "baz" do
        T.bind(self, T.class_of(Formula))
        url "baz-1.0"
        link_overwrite "bin/baz"
      end
      allow(formula_with_explicit_overwrite).to receive(:link_overwrite_keg_name).and_return("baz")
      allow(Formulary).to receive(:factory).with("baz").and_return(formula_with_explicit_overwrite)

      expect(formula_with_explicit_overwrite.link_overwrite?(HOMEBREW_PREFIX/"bin/baz")).to be true
    end

    it "matches wildcards in link_overwrite paths against missing conflicts", :aggregate_failures do
      formula_with_wildcard_overwrite = formula "baz" do
        T.bind(self, T.class_of(Formula))
        url "baz-1.0"
        link_overwrite "lib/python*/site-packages/baz.py"
      end
      site_packages = HOMEBREW_PREFIX/"lib/python3.14/site-packages"

      expect(formula_with_wildcard_overwrite.link_overwrite?(site_packages/"baz.py")).to be true
      expect(formula_with_wildcard_overwrite.link_overwrite?(site_packages/"other.py")).to be false
    end

    it "allows existing related keg names through implied overwrites" do
      allow(versioned_formula).to receive(:link_overwrite_keg_name).and_return("foo")
      allow(Formulary).to receive(:factory).with("foo").and_return(related_formula)

      expect(versioned_formula.link_overwrite?(HOMEBREW_PREFIX/"bin/foo")).to be true
    end

    it "allows deleted related keg names through implied overwrites" do
      allow(versioned_formula).to receive(:link_overwrite_keg_name).and_return("foo-old")
      allow(Formulary).to receive(:factory).with("foo-old").and_raise(FormulaUnavailableError.new("foo-old"))
      allow(related_formula).to receive_messages(oldnames: ["foo-old"], aliases: [])

      expect(versioned_formula.link_overwrite?(HOMEBREW_PREFIX/"bin/foo")).to be true
    end

    it "returns false for missing conflicts without explicit or implied overwrites" do
      formula_without_overwrites = formula("qux", url: "qux-1.0")
      allow(formula_without_overwrites).to receive_messages(link_overwrite_keg_name: :missing,
                                                            link_overwrite_formulae: [])

      expect(formula_without_overwrites.link_overwrite?(HOMEBREW_PREFIX/"bin/qux")).to be false
    end
  end

  describe "#implied_link_overwrite?" do
    let(:versioned_formula) do
      formula "foo@22" do
        T.bind(self, T.class_of(Formula))
        url "foo-22.0"
      end
    end

    let(:related_formula) do
      formula "foo" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
    end

    before do
      allow(related_formula).to receive_messages(oldnames: ["foo-old"], aliases: ["foo-alias"])
    end

    it "does not allow missing conflicts without actual related formulae" do
      expect(versioned_formula.implied_link_overwrite?(:missing, [])).to be false
    end

    it "does not allow non-Homebrew conflicts" do
      expect(versioned_formula.implied_link_overwrite?(nil, [related_formula])).to be false
    end

    it "does not allow missing conflicts even when related formulae exist" do
      expect(versioned_formula.implied_link_overwrite?(:missing, [related_formula])).to be false
    end

    it "allows related keg names via oldnames" do
      expect(versioned_formula.implied_link_overwrite?("foo-old", [related_formula])).to be true
    end

    it "allows related keg names via aliases" do
      expect(versioned_formula.implied_link_overwrite?("foo-alias", [related_formula])).to be true
    end

    it "does not allow unrelated keg names" do
      expect(versioned_formula.implied_link_overwrite?("bar", [related_formula])).to be false
    end
  end

  def expect_no_installed_alias(formula, expected_name)
    build_values_with_no_installed_alias = [
      BuildOptions.new(Options.new, formula.options),
      Tab.new(source: { "path" => formula.path.to_s }),
    ]
    build_values_with_no_installed_alias.each do |build|
      formula.build = build
      expect(formula.installed_alias_path).to be_nil
      expect(formula.installed_alias_name).to be_nil
      expect(formula.full_installed_alias_name).to be_nil
      expect(formula.full_installed_specified_name).to eq(expected_name)
    end
  end

  def install_alias(formula, alias_path)
    alias_path.dirname.mkpath
    FileUtils.ln_sf formula.path, alias_path
    formula.build = Tab.new(source: { "path" => alias_path.to_s })
  end

  context "with a core alias" do
    let(:f) { formula(url: "foo-1.0") }

    let(:alias_name) { "bar" }

    let(:alias_path) { CoreTap.instance.alias_dir/alias_name }

    example "reports installed alias names", :aggregate_failures do
      expect_no_installed_alias(f, f.name)
      install_alias(f, alias_path)
      expect(f).to have_attributes({
        installed_alias_path:          alias_path,
        installed_alias_name:          alias_name,
        full_installed_alias_name:     alias_name,
        full_installed_specified_name: alias_name,
      })
    end
  end

  context "with a tap alias" do
    let(:test_tap) { Tap.fetch("user", "repo") }

    let(:f) do
      name = "foo"
      formula(name, path: test_tap.path/"Formula/#{name}.rb", url: "foo-1.0")
    end

    let(:alias_name) { "bar" }

    let(:alias_path) { test_tap.alias_dir/alias_name }

    after { FileUtils.rm_rf HOMEBREW_LIBRARY/"Taps/user" }

    example "reports installed alias names", :aggregate_failures do
      expect_no_installed_alias(f, f.full_name)
      full_alias_name = "#{test_tap.user}/#{test_tap.repository}/#{alias_name}"
      install_alias(f, alias_path)
      expect(f).to have_attributes({
        installed_alias_path:          alias_path,
        installed_alias_name:          alias_name,
        full_installed_alias_name:     full_alias_name,
        full_installed_specified_name: full_alias_name,
      })
    end
  end

  specify "#prefix" do
    f = Testball.new
    expect(f.prefix).to eq(HOMEBREW_CELLAR/f.name/"0.1").and be_a(Pathname)
  end

  example "revised prefix" do
    f = Class.new(Testball) { revision(1) }.new
    expect(f.prefix).to eq(HOMEBREW_CELLAR/f.name/"0.1_1")
  end

  example "compatibility_version" do
    f = Class.new(Testball) { compatibility_version(1) }.new
    expect(f.class.compatibility_version).to eq(1)
  end

  describe "installed versions" do
    let(:f) do
      formula do
        T.bind(self, T.class_of(Formula))
        url "foo"
        version "1.0"
      end
    end

    specify "#any_version_installed?", :aggregate_failures do
      expect(f).not_to have_any_version_installed

      prefix = HOMEBREW_CELLAR/f.name/"0.1"
      prefix.mkpath
      FileUtils.touch prefix/AbstractTab::FILENAME

      expect(f).to have_any_version_installed
    end
  end

  describe "opt bin" do
    let(:f) do
      formula do
        T.bind(self, T.class_of(Formula))
        url "foo"
        version "1.0"
      end
    end

    specify "#formula_opt_bin" do
      expect(f.formula_opt_bin("foo")).to eq(HOMEBREW_PREFIX/"opt/foo/bin")
    end
  end

  describe "#migration_needed?" do
    let(:f) { Testball.new("newname") }

    let(:oldname_prefix) { HOMEBREW_CELLAR/"oldname/2.20" }

    let(:oldname_tab) { Tab.empty }

    before do
      f.oldnames = ["oldname"]
      f.tap = CoreTap.instance
      oldname_prefix.mkpath
      oldname_tab.tabfile = oldname_prefix/AbstractTab::FILENAME
      oldname_tab.write
    end

    it "ignores installs without a tap" do
      expect(f).not_to need_migration
    end

    context "with the original tap recorded" do
      before do
        (oldname_prefix/AbstractTab::FILENAME).unlink
        oldname_tab.source["tap"] = "homebrew/core"
        oldname_tab.write
      end

      it "requires migration only until the new name is installed", :aggregate_failures do
        expect(f).to need_migration
        (HOMEBREW_CELLAR/"newname/2.10").mkpath
        expect(f).not_to need_migration
      end

      it "counts the formula as outdated until it is migrated" do
        expect(f.outdated?).to be(true)
      end
    end
  end

  describe "#oldnames" do
    let(:test_tap) { Tap.fetch("homebrew", "foo") }

    specify "ignores same-name cask-to-formula migrations" do
      allow(Tap).to receive(:tap_migration_oldnames).with(test_tap, "same-name-cask").and_return(["same-name-cask"])

      expect(formula("same-name-cask", tap: test_tap) do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/same-name-cask-1.0.tar.gz"
      end.oldnames).to be_empty
    end
  end

  describe "#latest_version_installed?" do
    let(:f) { Testball.new }

    it "returns false if the #latest_installed_prefix is not a directory" do
      allow(f).to receive(:latest_installed_prefix).and_return(instance_double(Pathname, directory?: false))
      expect(f).not_to be_latest_version_installed
    end

    it "returns false if the #latest_installed_prefix is empty" do
      allow(f).to receive(:latest_installed_prefix)
        .and_return(instance_double(Pathname, directory?: true, empty?: true))
      expect(f).not_to be_latest_version_installed
    end

    it "returns true if the #latest_installed_prefix is not empty" do
      allow(f).to receive(:latest_installed_prefix)
        .and_return(instance_double(Pathname, directory?: true, empty?: false))
      expect(f).to be_latest_version_installed
    end
  end

  describe "#latest_installed_prefix" do
    let(:f) do
      formula do
        T.bind(self, T.class_of(Formula))
        url "foo"
        version "1.9"
        head "foo"
      end
    end

    let(:stable_prefix) { HOMEBREW_CELLAR/f.name/f.version }
    let(:head_prefix) { HOMEBREW_CELLAR/f.name/f.head.version }

    it "is the same as #prefix by default" do
      expect(f.latest_installed_prefix).to eq(f.prefix)
    end

    it "returns the stable prefix if it is installed" do
      stable_prefix.mkpath
      expect(f.latest_installed_prefix).to eq(stable_prefix)
    end

    it "returns the head prefix if it is installed" do
      head_prefix.mkpath
      expect(f.latest_installed_prefix).to eq(head_prefix)
    end

    it "returns the stable prefix if head is outdated" do
      head_prefix.mkpath

      tab = Tab.empty
      tab.tabfile = head_prefix/AbstractTab::FILENAME
      tab.source["versions"] = { "stable" => "1.0" }
      tab.write

      expect(f.latest_installed_prefix).to eq(stable_prefix)
    end

    it "returns the head prefix if the active specification is :head" do
      f.active_spec = :head
      expect(f.latest_installed_prefix).to eq(head_prefix)
    end
  end

  describe "#latest_head_prefix" do
    let(:f) { Testball.new }

    before do
      stamps_with_revisions = [
        [111111, 1],
        [222222, 0],
        [222222, 1],
        [222222, 2],
      ]

      stamps_with_revisions.each do |stamp, revision|
        version = "HEAD-#{stamp}"
        version = "#{version}_#{revision}" unless revision.zero?

        prefix = f.rack/version
        prefix.mkpath

        tab = Tab.empty
        tab.tabfile = prefix/AbstractTab::FILENAME
        tab.source_modified_time = stamp
        tab.write
      end
    end

    it "returns the latest head prefix" do
      prefix = HOMEBREW_CELLAR/f.name/"HEAD-222222_2"

      expect(f.latest_head_prefix).to eq(prefix)
    end
  end

  describe "#latest_head_pkg_version" do
    def install_head_tab(prefix, stable_version)
      prefix.mkpath
      tab = Tab.empty
      tab.tabfile = prefix/AbstractTab::FILENAME
      tab.source["versions"] = { "stable" => stable_version }
      tab.write
    end

    it "returns the installed version when the head spec is not a VCS" do
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "foo"
        version "2.0"
        head "foo.tar.gz"
      end

      install_head_tab(f.rack/"HEAD", "1.0")

      expect(f.latest_head_pkg_version).to eq(PkgVersion.new(Version.new("HEAD"), 0))
    end

    test_each(%w[1.0 2.0]) do |installed_stable_version|
      context "with a local HEAD repository" do
        let(:repo) { mktmpdir }

        let(:f) do
          head_url = "file://#{repo}"
          formula "testball" do
            T.bind(self, T.class_of(Formula))
            url "foo"
            version "2.0"
            head head_url, using: :git
          end
        end

        let(:git) { ->(*args) { Utils.safe_popen_read("git", "-C", repo, *args).chomp } }

        let(:downloader) { f.head.downloader }

        let(:new_commit) { git.call("rev-parse", "--short=7", "HEAD") }

        before do
          git.call("-c", "init.defaultBranch=master", "init", "-q")
          git.call("commit", "-q", "--allow-empty", "-m", "old")
          old_commit = git.call("rev-parse", "--short=7", "HEAD")

          git.call("clone", "-q", ".", downloader.cached_location.to_s)
          git.call("commit", "-q", "--allow-empty", "-m", "new")
          new_commit

          install_head_tab(f.rack/"HEAD-#{old_commit}", installed_stable_version)
        end

        it "fetches the new HEAD commit once when the installed stable version is #{installed_stable_version}" do
          aggregate_failures do
            expect(downloader).to receive(:fetch).once.and_call_original
            expect(f.latest_head_pkg_version(fetch_head: true).to_s).to eq("HEAD-#{new_commit}")
          end
        end
      end
    end
  end

  specify "equality", :aggregate_failures do
    x = Testball.new
    y = Testball.new

    expect(x).to eq(y)
    expect(x).to eql(y)
    expect(x.hash).to eq(y.hash)
  end

  specify "inequality", :aggregate_failures do
    x = Testball.new("foo")
    y = Testball.new("bar")

    expect(x).not_to eq(y)
    expect(x).not_to eql(y)
    expect(x.hash).not_to eq(y.hash)
  end

  specify "comparison with non formula objects does not raise" do
    expect(Object.new).not_to eq(Testball.new)
  end

  specify "#<=>" do
    expect(Testball.new <=> Object.new).to be_nil
  end

  describe "#installed_alias_path" do
    example "alias paths with build options" do
      alias_path = (CoreTap.instance.alias_dir/"another_name")

      f = formula(alias_path:, url: "foo-1.0")
      f.build = BuildOptions.new(Options.new, f.options)

      expect(f).to have_attributes(alias_path: eq(alias_path), installed_alias_path: be_nil)
    end

    example "alias paths with tab with non alias source path" do
      alias_path = (CoreTap.instance.alias_dir/"another_name")
      source_path = CoreTap.instance.new_formula_path("another_other_name")

      f = formula(alias_path:, url: "foo-1.0")
      f.build = Tab.new(source: { "path" => source_path.to_s })

      expect(f).to have_attributes(alias_path: eq(alias_path), installed_alias_path: be_nil)
    end

    example "alias paths with tab with alias source path" do
      alias_path = (CoreTap.instance.alias_dir/"another_name")
      source_path = (CoreTap.instance.alias_dir/"another_other_name")

      f = formula(alias_path:, url: "foo-1.0")
      f.build = Tab.new(source: { "path" => source_path.to_s })
      CoreTap.instance.alias_dir.mkpath
      FileUtils.ln_sf f.path, source_path

      expect(f).to have_attributes(alias_path: eq(alias_path), installed_alias_path: eq(source_path))
    end
  end

  describe "::inreplace" do
    specify "raises build error on failure" do
      f = formula(url: "https://brew.sh/test-1.0.tbz")

      expect { f.inreplace([]) }.to raise_error(BuildError)
    end

    specify "replaces text in file" do
      file = mktmpdir/"test"
      file.binwrite(<<~EOS)
        ab
        bc
        cd
      EOS
      f = formula(url: "https://brew.sh/test-1.0.tbz")
      f.inreplace(file) do |s|
        s.gsub!("bc", "yz")
      end
      expect(file.binread).to eq <<~EOS
        ab
        yz
        cd
      EOS
    end
  end

  describe "::rack_installed?" do
    it "is true when the rack has a keg" do
      (HOMEBREW_CELLAR/"foo/1.0").mkpath
      expect(described_class.rack_installed?("homebrew/core/foo")).to be(true)
    end

    it "is false when the rack is empty" do
      (HOMEBREW_CELLAR/"foo").mkpath
      expect(described_class.rack_installed?("foo")).to be(false)
    end

    it "is false when there is no rack" do
      expect(described_class.rack_installed?("foo")).to be(false)
    end
  end

  describe "::installed_with_alias_path" do
    specify "with alias path with nil" do
      expect(described_class.installed_with_alias_path(nil)).to be_empty
    end

    context "with a path" do
      let!(:alias_path) { CoreTap.instance.alias_dir/"alias" }

      let(:formula_with_alias) { formula("foo", url: "foo-1.0") }

      before do
        different_alias_path = CoreTap.instance.alias_dir/"another_alias"

        formula_with_alias.build = Tab.new(source: { "path" => alias_path.to_s })

        formula_without_alias = formula("bar", url: "bar-1.0")
        formula_without_alias.build = Tab.new(source: { "path" => formula_without_alias.path.to_s })

        formula_with_different_alias = formula("baz", url: "baz-1.0")
        formula_with_different_alias.build = Tab.new(source: { "path" => different_alias_path.to_s })

        formulae = [
          formula_with_alias,
          formula_without_alias,
          formula_with_different_alias,
        ]

        allow(described_class).to receive(:installed).and_return(formulae)
      end

      specify "with alias path" do
        CoreTap.instance.alias_dir.mkpath
        FileUtils.ln_sf formula_with_alias.path, alias_path

        expect(described_class.installed_with_alias_path(alias_path)).to eq([formula_with_alias])
      end
    end
  end

  specify ".url" do
    f = formula(url: "foo-1.0")

    expect(f.class.url).to eq("foo-1.0")
  end

  context "with a homepage requiring a human browser check" do
    let(:f) do
      formula do
        T.bind(self, T.class_of(Formula))
        homepage "https://brew.sh", browsed: "2026-07-26"
        url "https://brew.sh/test-1.0.tar.gz"
      end
    end

    specify ".homepage with a human browser check" do
      expect(f.homepage_browsed).to eq(Date.new(2026, 7, 26))
    end
  end

  context "with a human browser check" do
    let(:test_formula) do
      formula do
        T.bind(self, T.class_of(Formula))
        homepage browsed: "2026-07-26"
      end
    end

    specify ".homepage requires a URL" do
      expect { test_formula }.to raise_error(ArgumentError, "`browsed` requires a homepage URL")
    end
  end

  it "clears the browser check when a formula changes homepage" do
    klass = Class.new(Formula) do
      homepage "https://brew.sh/", browsed: "2026-07-26"
      homepage "https://docs.brew.sh/"
    end

    expect(klass.homepage_browsed).to be_nil
  end

  context "with a stable and HEAD spec" do
    let(:f) do
      formula do
        T.bind(self, T.class_of(Formula))
        homepage "https://brew.sh"

        url "https://brew.sh/test-0.1.tbz"
        mirror "https://example.org/test-0.1.tbz"
        sha256 TEST_SHA256

        head "https://brew.sh/test.git", tag: "foo"
      end
    end

    specify "spec integration", :aggregate_failures do
      expect(f).to have_attributes({
        homepage: "https://brew.sh",
        version:  Version.new("0.1"),
      })
      expect(f).to be_stable
      expect(f.build).to be_a(BuildOptions)
      expect(f.stable.version).to eq(Version.new("0.1"))
      expect(f.head.version).to eq(Version.new("HEAD"))
    end
  end

  describe "active spec assignment" do
    let(:f) do
      formula do
        T.bind(self, T.class_of(Formula))
        url "foo"
        version "1.0"
        revision 1
      end
    end

    specify "#active_spec=", :aggregate_failures do
      expect(f.active_spec_sym).to eq(:stable)
      expect(f.active_spec).to eq(f.stable)
      expect(f.pkg_version.to_s).to eq("1.0_1")

      expect { f.active_spec = :head }.to raise_error(FormulaSpecificationError)
      expect { f.active_spec = :name }.to raise_error(FormulaSpecificationError)
    end
  end

  specify "class specs are always initialized" do
    f = formula(url: "foo-1.0")

    expect([f.class.stable, f.class.head]).to all(be_a(SoftwareSpec))
  end

  specify "instance specs have different references", :aggregate_failures do
    f = Testball.new
    f2 = Testball.new

    expect(f.stable&.owner).to equal(f)
    expect(f2.stable&.owner).to equal(f2)
  end

  specify "incomplete instance specs are not accessible" do
    f = formula(url: "foo-1.0")

    expect(f.head).to be_nil
  end

  describe "#ensure_installed!" do
    let(:f) do
      formula(url: "foo-1.2.3")
    end

    let(:executable) { Pathname.new("/usr/bin/foo") }

    it "uses a system executable without checking the version by default", :aggregate_failures do
      allow(f).to receive(:which).with("foo", ORIGINAL_PATHS).and_return(executable)

      expect(SystemCommand).not_to receive(:run)
      expect(f).not_to receive(:any_version_installed?)

      expect(f.ensure_installed!(executable: "foo", output_to_stderr: false)).to eq(executable)
    end

    it "uses a matching system executable when latest is requested" do
      allow(f).to receive(:which).with("foo", ORIGINAL_PATHS).and_return(executable)
      allow(SystemCommand).to receive(:run)
        .with(executable, args: ["--version"], print_stderr: false)
        .and_return(instance_double(SystemCommand::Result, success?: true, stdout: "foo 1.2.3\n"))

      expect(f.ensure_installed!(executable: "foo", latest: true, output_to_stderr: false)).to eq(executable)
    end

    it "passes custom version arguments to the version check" do
      allow(f).to receive(:which).with("foo", ORIGINAL_PATHS).and_return(executable)
      allow(SystemCommand).to receive(:run)
        .with(executable, args: ["-version"], print_stderr: false)
        .and_return(instance_double(SystemCommand::Result, success?: true, stdout: "1.2.3\n"))

      expect(f.ensure_installed!(executable: "foo", latest: true, output_to_stderr: false,
                                 version_args: ["-version"])).to eq(executable)
    end

    it "returns the brewed executable path when the system version does not match latest" do
      allow(f).to receive(:which).with("foo", ORIGINAL_PATHS).and_return(executable)
      allow(SystemCommand).to receive(:run)
        .with(executable, args: ["--version"], print_stderr: false)
        .and_return(instance_double(SystemCommand::Result, success?: true, stdout: "foo 1.2.2\n"))
      allow(f).to receive_messages(any_version_installed?: true, latest_version_installed?: true)

      expect(f.ensure_installed!(executable: "foo", latest: true, output_to_stderr: false)).to eq(f.opt_bin/"foo")
    end

    it "installs a missing formula, reports it on stderr and returns the formula", :aggregate_failures do
      expect(Utils::BrewCommand).to receive(:run!).with("install", "--formula", f.full_name)

      expect { expect(f.ensure_installed!(reason: "testing")).to eq(f) }
        .to output(/Installing `#{f.name}` for testing\.\.\./).to_stderr_from_any_process
    end

    it "installs a missing formula without reporting it when quiet", :aggregate_failures do
      expect(Utils::BrewCommand).to receive(:run!).with("install", "--formula", f.full_name)

      expect { f.ensure_installed!(quiet: true) }.not_to output.to_stderr_from_any_process
    end

    it "upgrades an outdated formula when the latest version is requested", :aggregate_failures do
      outdated_keg = f.prefix("1.2.2")
      outdated_keg.mkpath
      FileUtils.touch outdated_keg/AbstractTab::FILENAME
      expect(Utils::BrewCommand).to receive(:run!).with("upgrade", "--formula", f.full_name)

      expect { f.ensure_installed!(latest: true) }
        .to output(/Upgrading `#{f.name}`\.\.\./).to_stderr_from_any_process
    end

    it "reinstalls a formula whose runtime dependencies are missing", :aggregate_failures do
      f.prefix.mkpath
      tab = Tab.empty
      tab.tabfile = f.prefix/AbstractTab::FILENAME
      tab.runtime_dependencies = [{ "full_name" => "missing-dependency", "version" => "1.0" }]
      tab.write
      expect(Utils::BrewCommand).to receive(:run!).with("reinstall", "--formula", f.full_name)

      expect { f.ensure_installed! }
        .to output(/Reinstalling `#{f.name}`\.\.\./).to_stderr_from_any_process
    end
  end

  context "with attributes declared before the specs" do
    let(:f) do
      formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"

        depends_on "foo"
      end
    end

    it "honours the attributes" do
      expect([f.class.stable.deps.first.name, f.class.head.deps.first.name]).to all(eq("foo"))
    end
  end

  describe "#pkg_version" do
    specify "simple version" do
      f = formula(url: "foo-1.0.bar")

      expect(f.pkg_version).to eq(PkgVersion.parse("1.0"))
    end

    specify "version with revision" do
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0.bar"
        revision 1
      end

      expect(f.pkg_version).to eq(PkgVersion.parse("1.0_1"))
    end

    specify "head uses revisions" do
      f = formula "test", spec: :head do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0.bar"
        revision 1

        head "foo"
      end

      expect(f.pkg_version).to eq(PkgVersion.parse("HEAD_1"))
    end
  end

  describe "HEAD versions" do
    let(:f) do
      formula do
        T.bind(self, T.class_of(Formula))
        head "foo", using: :git
      end
    end

    before do
      cached_location = f.head.downloader.cached_location
      cached_location.mkpath
      cached_location.cd do
        FileUtils.touch "LICENSE"

        system("git", "init")
        system("git", "add", "--all")
        system("git", "commit", "-m", "Initial commit")
      end

      f.update_head_version
    end

    specify "#update_head_version" do
      expect(f.head.version).to eq(Version.new("HEAD-5658946"))
    end

    it "keeps the build environment's PATH when looking up the HEAD commit" do
      build_environment_path = "/formula_spec/build_environment/bin"
      ENV["HOMEBREW_ENV"] = "super"
      ENV["PATH"] = build_environment_path
      lookup_path = T.let(nil, T.nilable(String))
      allow(f.head.downloader).to receive(:last_commit) do
        lookup_path = ENV.fetch("PATH")
        "5658946"
      end

      f.update_head_version

      expect(lookup_path).to eq(build_environment_path)
    end
  end

  describe "formula descriptions" do
    let(:f) do
      formula do
        T.bind(self, T.class_of(Formula))
        desc "a formula"

        url "foo-1.0"
      end
    end

    specify "#desc" do
      expect(f.desc).to eq("a formula")
    end
  end

  describe "post-install hooks" do
    let!(:f1) do
      formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"

        def post_install
          # do nothing
        end
      end
    end

    specify "#post_install_defined?", :aggregate_failures do
      f2 = formula(url: "foo-1.0")

      expect(f1).to have_post_install_defined
      expect(f2).not_to have_post_install_defined
    end
  end

  describe "fetch hooks" do
    let!(:f1) do
      formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"

        def fetch
          # do nothing
        end
      end
    end

    specify "#fetch_defined?", :aggregate_failures do
      f2 = formula(url: "foo-1.0")

      expect(f1).to have_fetch_defined
      expect(f2).not_to have_fetch_defined
    end
  end

  describe "#run_post_install" do
    let(:env) { {} }

    let(:f) { formula(url: "foo-1.0") }

    before do
      allow(Tab).to receive(:for_formula).with(f).and_return(f.build)
    end

    specify "prevents build tools from reading user configuration", :aggregate_failures do
      allow(f).to receive(:odeprecated)
      allow(f).to receive(:post_install) { env.replace(ENV.to_hash) }
      expect(Dir).to receive(:mktmpdir).with("#{f.name}-postinstall-", HOMEBREW_TEMP).and_call_original

      f.run_post_install

      expect(env).to include({
        "GIT_CONFIG_GLOBAL"     => Utils::Git.no_global_config_file,
        "GIT_TERMINAL_PROMPT"   => "0",
        "GOENV"                 => "off",
        "NPM_CONFIG_USERCONFIG" => File::NULL,
        "PIP_CONFIG_FILE"       => File::NULL,
        "XDG_CONFIG_HOME"       => "#{env.fetch("HOME")}/.config",
      })
    end

    specify "runs install steps before the remaining hook", :aggregate_failures do
      allow(f).to receive_messages(post_install_steps_defined?: true, post_install_defined?: true)
      expect(f).to receive(:run_post_install_steps).ordered
      expect(f).to receive(:odeprecated).with("`post_install`", "`post_install_steps`").ordered
      expect(f).to receive(:post_install).ordered

      f.run_post_install
    end
  end

  describe "post-install steps" do
    let(:f) do
      formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"

        post_install_steps do
          mkdir_p "log/foo", base: :var
          touch "foo/marker", base: :var
          move "move-source", "move-target"
          move_contents "children-source", "children-target"
          symlink "move-target", "linked-target", source_base: :relative, remove_on_uninstall: true
        end
      end
    end

    specify "#post_install_steps", :aggregate_failures do
      expect(f.post_install_steps).to eq([
        { "type" => "mkdir_p", "path" => { "base" => "var", "path" => "log/foo" } },
        { "type" => "touch", "path" => { "base" => "var", "path" => "foo/marker" } },
        {
          "type"      => "move",
          "source"    => { "base" => "prefix", "path" => "move-source" },
          "target"    => { "base" => "prefix", "path" => "move-target" },
          "overwrite" => true,
        },
        {
          "type"   => "move_contents",
          "source" => { "base" => "prefix", "path" => "children-source" },
          "target" => { "base" => "prefix", "path" => "children-target" },
        },
        {
          "type"      => "symlink",
          "source"    => { "base" => "relative", "path" => "move-target" },
          "target"    => { "base" => "prefix", "path" => "linked-target" },
          "uninstall" => true,
        },
      ])
      expect(f.post_install_steps_defined?).to be(true)
      expect(f.to_hash["post_install_steps"]).to eq(f.post_install_steps)
    end
  end

  describe "#post_install_steps" do
    let(:f) do
      formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"

        post_install_steps { touch "foo/marker" }
      end
    end

    specify "does not default paths to var" do
      expect(f.post_install_steps).to eq([
        { "type" => "touch", "path" => { "path" => "foo/marker" } },
      ])
    end

    specify "accepts steps given as hashes instead of a block" do
      formula_with_step_hashes = formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"

        post_install_steps({ type: :mkdir_p, path: { base: :var, path: "log/foo" } })
      end

      expect(formula_with_step_hashes.post_install_steps).to eq([
        { "type" => "mkdir_p", "path" => { "base" => "var", "path" => "log/foo" } },
      ])
    end
  end

  context "with an empty block" do
    let(:test_formula) do
      formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"

        # This intentionally declares no steps to test definition tracking.
        # rubocop:disable Lint/EmptyBlock
        post_install_steps do
        end
        # rubocop:enable Lint/EmptyBlock
      end
    end

    specify "reports whether post-install steps are defined" do
      expect(test_formula).to have_attributes(post_install_steps: be_empty, post_install_steps_defined?: be(true))
    end
  end

  context "with #post_install" do
    let(:test_formula) do
      formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"

        # This intentionally declares no steps to test definition tracking.
        # rubocop:disable Lint/EmptyBlock
        post_install_steps do
        end
        # rubocop:enable Lint/EmptyBlock

        def post_install; end
      end
    end

    specify "#post_install_steps can coexist" do
      expect([test_formula.post_install_steps_defined?, test_formula.post_install_defined?]).to all(be(true))
    end
  end

  describe "#run_post_install_steps" do
    let(:post_install_steps_formula) do
      formula "post-install-steps-prefix" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"

        post_install_steps do
          symlink "source", "linked"
        end
      end
    end

    let(:f) { post_install_steps_formula }

    let!(:versioned_prefix) { f.rack/f.pkg_version.to_s }

    before do
      FileUtils.rm_f f.opt_prefix
      versioned_prefix.mkpath
      f.opt_prefix.parent.mkpath
      FileUtils.ln_s versioned_prefix, f.opt_prefix

      f.run_post_install_steps
    end

    it "uses the versioned prefix" do
      expect((versioned_prefix/"linked").readlink).to eq(versioned_prefix/"source")
    ensure
      FileUtils.rm_f f.opt_prefix
      FileUtils.rm_rf f.rack
    end
  end

  describe "#install_etc_var" do
    let(:f) do
      formula "config-upgrade" do
        T.bind(self, T.class_of(Formula))
        url "foo-2.0"
        version "2.0"
      end
    end
    let(:config_file) { HOMEBREW_PREFIX/"etc/config-upgrade.conf" }
    let(:default_config_file) { Pathname("#{config_file}.default") }
    let(:old_default_file) { f.rack/"1.0/.bottle/etc/config-upgrade.conf" }
    let(:new_default_file) { f.bottle_prefix/"etc/config-upgrade.conf" }

    before do
      FileUtils.rm_rf f.rack
      FileUtils.rm_f config_file
      FileUtils.rm_f default_config_file

      old_default_file.dirname.mkpath
      old_default_file.write "old\n"
      new_default_file.dirname.mkpath
      new_default_file.write "new\n"
      config_file.dirname.mkpath
    end

    it "replaces config that matches the previous default" do
      config_file.write "old\n"

      f.install_etc_var

      expect([config_file.read, default_config_file.exist?]).to eq(["new\n", false])
    end

    it "writes a default file when the config was modified" do
      config_file.write "custom\n"

      f.install_etc_var

      expect([config_file.read, default_config_file.read]).to eq(["custom\n", "new\n"])
    end

    it "replaces config that matches the previous default when the keg is opt-linked" do
      config_file.write "old\n"
      Keg.new(f.rack/"2.0").optlink

      f.install_etc_var

      expect([config_file.read, default_config_file.exist?]).to eq(["new\n", false])
    end
  end

  specify "test fixtures" do
    f1 = formula(url: "foo-1.0")

    expect(f1.test_fixtures("foo")).to eq(Pathname.new("#{HOMEBREW_LIBRARY_PATH}/test/support/fixtures/foo"))
  end

  describe "#livecheck" do
    let(:f) do
      formula do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/test-1.0.tbz"
        livecheck do
          skip "foo"
          url "https://brew.sh/test/releases"
          regex(/test-v?(\d+(?:\.\d+)+)\.t/i)
        end
      end
    end

    specify "#livecheck" do
      expect(f.livecheck).to have_attributes({
        skip?:    be(true),
        skip_msg: "foo",
        url:      "https://brew.sh/test/releases",
        regex:    eq(/test-v?(\d+(?:\.\d+)+)\.t/i),
      })
    end
  end

  describe "#livecheck_defined?" do
    it "returns the configured livecheck from a formula block" do
      klass = Class.new(described_class)
      expect(klass.livecheck { skip "archived" }).to equal(klass.livecheck)
    end

    specify "no `livecheck` block defined" do
      f = formula(url: "https://brew.sh/test-1.0.tbz")

      expect(f.livecheck_defined?).to be false
    end

    specify "`livecheck` block defined" do
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/test-1.0.tbz"
        livecheck do
          regex(/test-v?(\d+(?:\.\d+)+)\.t/i)
        end
      end

      expect(f.livecheck_defined?).to be true
    end

    specify "livecheck references Formula URL" do
      f = formula do
        T.bind(self, T.class_of(Formula))
        homepage "https://brew.sh/test"

        url "https://brew.sh/test-1.0.tbz"
        livecheck do
          url :homepage
          regex(/test-v?(\d+(?:\.\d+)+)\.t/i)
        end
      end

      expect(f.livecheck.url).to eq(:homepage)
    end
  end

  describe "#service" do
    specify "no service defined" do
      f = formula(url: "https://brew.sh/test-1.0.tbz")

      expect(f.service.to_hash).to eq({})
    end

    context "with a complex service" do
      let(:f) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/test-1.0.tbz"

          service do
            T.bind(self, Homebrew::Service)
            run [opt_bin/"beanstalkd"]
            run_type :immediate
            error_log_path var/"log/beanstalkd.error.log"
            log_path var/"log/beanstalkd.log"
            working_dir var
            keep_alive true
          end
        end
      end

      specify "service complicated" do
        expect(f.service.to_hash.keys)
          .to contain_exactly(:run, :run_type, :error_log_path, :log_path, :working_dir, :keep_alive)
      end
    end

    context "with a simple run command" do
      let(:f) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/test-1.0.tbz"
          service do
            T.bind(self, Homebrew::Service)
            run opt_bin/"beanstalkd"
          end
        end
      end

      specify "service uses simple run" do
        expect(f.service.to_hash.keys).to contain_exactly(:run, :run_type)
      end
    end

    context "with custom service names only" do
      let(:f) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/test-1.0.tbz"
          service { name macos: "custom.macos.beanstalkd", linux: "custom.linux.beanstalkd" }
        end
      end

      specify "service with only custom names", :aggregate_failures do
        expect(f.plist_name).to eq("custom.macos.beanstalkd")
        expect(f.plist_names).to eq(["custom.macos.beanstalkd"])
        expect(f.service_name).to eq("custom.linux.beanstalkd")
        expect(f.service_names).to eq(["custom.linux.beanstalkd"])
        expect(f.service.to_hash.keys).to contain_exactly(:name)
      end
    end

    context "when serialized" do
      let!(:canonical_formula) do
        formula("canonical_name", url: "https://brew.sh/canonical-1.0.tbz") do
          T.bind(self, T.class_of(Formula))
          service do
            T.bind(self, Homebrew::Service)
            name macos: "sh.brew.canonical_name"
          end
        end
      end

      let(:legacy_formula) do
        formula("legacy_name", url: "https://brew.sh/legacy-1.0.tbz") do
          T.bind(self, T.class_of(Formula))
          service do
            T.bind(self, Homebrew::Service)
            name macos: "homebrew.mxcl.legacy_name"
          end
        end
      end

      specify "explicit default and compatible macOS service names remain explicit" do
        expect([
          canonical_formula.service.to_hash,
          canonical_formula.plist_names,
          legacy_formula.service.to_hash,
          legacy_formula.plist_names,
        ]).to eq([
          { name: { macos: "sh.brew.canonical_name" } },
          ["sh.brew.canonical_name"],
          { name: { macos: "homebrew.mxcl.legacy_name" } },
          ["homebrew.mxcl.legacy_name"],
        ])
      end
    end

    context "with explicit default and compatible systemd service names" do
      let!(:legacy_formula) do
        formula("legacy_name", url: "https://brew.sh/legacy-1.0.tbz") do
          T.bind(self, T.class_of(Formula))
          service do
            T.bind(self, Homebrew::Service)
            name linux: "homebrew.legacy_name"
          end
        end
      end

      let(:canonical_formula) do
        formula("canonical_name", url: "https://brew.sh/canonical-1.0.tbz") do
          T.bind(self, T.class_of(Formula))
          service do
            T.bind(self, Homebrew::Service)
            name linux: "sh.brew.canonical_name"
          end
        end
      end

      specify "preserves the names when serialising" do
        expect([
          legacy_formula.service.to_hash,
          legacy_formula.service_names,
          canonical_formula.service.to_hash,
          canonical_formula.service_names,
        ]).to eq([
          { name: { linux: "homebrew.legacy_name" } },
          ["homebrew.legacy_name"],
          { name: { linux: "sh.brew.canonical_name" } },
          ["sh.brew.canonical_name"],
        ])
      end
    end

    context "with an overridden plist_name" do
      let(:f) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/test-1.0.tbz"

          def plist_name = "custom.override.name"
        end
      end

      specify "service with an overridden plist_name" do
        expect(f).to have_attributes(
          plist_name:            "custom.override.name",
          plist_names:           eq(["custom.override.name"]),
          launchd_service_paths: eq([HOMEBREW_PREFIX/"opt/formula_name/custom.override.name.plist"]),
        )
      end
    end

    context "with an overridden service_name" do
      let(:f) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/test-1.0.tbz"

          def service_name = "custom.override.name"
        end
      end

      specify "service with an overridden service_name" do
        expect(f).to have_attributes(
          service_name:          "custom.override.name",
          service_names:         eq(["custom.override.name"]),
          systemd_service_paths: eq([HOMEBREW_PREFIX/"opt/formula_name/custom.override.name.service"]),
        )
      end
    end

    specify "service helpers return data", :aggregate_failures do
      f = formula(url: "https://brew.sh/test-1.0.tbz")
      expect(f).to have_attributes({
        plist_name:            "sh.brew.formula_name",
        plist_names:           ["sh.brew.formula_name", "homebrew.mxcl.formula_name"],
        service_name:          "sh.brew.formula_name",
        service_names:         ["sh.brew.formula_name", "homebrew.formula_name"],
        launchd_service_path:  HOMEBREW_PREFIX/"opt/formula_name/sh.brew.formula_name.plist",
        launchd_service_paths: [
          HOMEBREW_PREFIX/"opt/formula_name/sh.brew.formula_name.plist",
          HOMEBREW_PREFIX/"opt/formula_name/homebrew.mxcl.formula_name.plist",
        ],
        systemd_service_path:  HOMEBREW_PREFIX/"opt/formula_name/sh.brew.formula_name.service",
        systemd_service_paths: [
          HOMEBREW_PREFIX/"opt/formula_name/sh.brew.formula_name.service",
          HOMEBREW_PREFIX/"opt/formula_name/homebrew.formula_name.service",
        ],
        systemd_timer_path:    HOMEBREW_PREFIX/"opt/formula_name/sh.brew.formula_name.timer",
        systemd_timer_paths:   [
          HOMEBREW_PREFIX/"opt/formula_name/sh.brew.formula_name.timer",
          HOMEBREW_PREFIX/"opt/formula_name/homebrew.formula_name.timer",
        ],
      })
    end
  end

  def formula_with_dependencies(name, source, *dependencies)
    formula(name) do
      T.bind(self, T.class_of(Formula))
      url source
      dependencies.each { |dependency| depends_on dependency }
    end
  end

  describe "dependency declarations" do
    before do
      # don't try to load/fetch gcc/glibc
      allow(DevelopmentTools).to receive_messages(needs_libc_formula?: false, needs_compiler_formula?: false)

      f1 = formula("f1", url: "f1-1.0")
      f2 = formula("f2", url: "f2-1.0")
      f3 = formula_with_dependencies("f3", "f3-1.0", { "f1" => :build }, "f2")
      f4 = formula_with_dependencies("f4", "f4-1.0", "f1")
      [f1, f2, f3, f4].each { |dependency| stub_formula_loader(dependency) }
    end

    specify "dependencies", :aggregate_failures do
      f5 = formula_with_dependencies("f5", "f5-1.0", { "f3" => :build }, "f4")
      expect(f5.deps.map(&:name)).to eq(["f3", "f4"])
      expect(f5.recursive_dependencies.map(&:name)).to eq(%w[f1 f2 f3 f4])
      expect(f5.runtime_dependencies.map(&:name)).to eq(["f1", "f4"])
    end
  end

  describe "#runtime_dependencies" do
    context "with an optional dependency from an unavailable tap" do
      before do
        tap_loader = double

        # don't try to load/fetch gcc/glibc
        allow(DevelopmentTools).to receive_messages(needs_libc_formula?: false, needs_compiler_formula?: false)

        allow(tap_loader).to receive(:get_formula).and_raise(RuntimeError, "tried resolving tap formula")
        allow(Formulary).to receive(:loader_for).with("foo/bar/f1").and_return(tap_loader)

        f2_path = Tap.fetch("baz", "qux").path/"Formula/f2.rb"
        stub_formula_loader(formula("f2", path: f2_path, url: "f2-1.0"), "baz/qux/f2")
      end

      let(:f3) do
        formula "f3" do
          T.bind(self, T.class_of(Formula))
          url "f3-1.0"

          depends_on "foo/bar/f1" => :optional
          depends_on "baz/qux/f2"
        end
      end

      it "skips the unavailable tap by default" do
        expect(f3.runtime_dependencies.map(&:name)).to eq(["baz/qux/f2"])
      end

      it "includes the optional dependency when requested" do
        described_class.clear_cache

        f1_path = Tap.fetch("foo", "bar").path/"Formula/f1.rb"
        stub_formula_loader(formula("f1", path: f1_path, url: "f1-1.0"), "foo/bar/f1")

        f3.build = BuildOptions.new(Options.create(["--with-f1"]), f3.options)

        expect(f3.runtime_dependencies.map(&:name)).to eq(["foo/bar/f1", "baz/qux/f2"])
      end
    end

    context "with undeclared direct dependencies" do
      let!(:test_formula) { Class.new(Testball).new }

      let!(:dependency) { formula("dependency", url: "f-1.0") }

      before do
        test_formula.brew { test_formula.install }
        keg = Keg.for(test_formula.latest_installed_prefix)
        keg.link
      end

      it "includes those dependencies" do
        linkage_checker = instance_double(LinkageChecker, "linkage checker", undeclared_deps: [dependency.name])
        allow(LinkageChecker).to receive(:new).and_return(linkage_checker)

        expect(test_formula.runtime_dependencies.map(&:name)).to eq [dependency.name]
      end
    end

    context "with invalid runtime_dependencies in the tab" do
      let(:test_formula) { Class.new(Testball).new }

      before do
        test_formula.brew { test_formula.install }
        tab = Tab.create(test_formula, DevelopmentTools.default_compiler, :libcxx)
        tab.runtime_dependencies = ["foo"]
        tab.write
      end

      it "handles the invalid dependencies" do
        keg = Keg.for(test_formula.latest_installed_prefix)
        keg.link

        expect(test_formula.runtime_dependencies.map(&:name)).to be_empty
      end
    end

    it "reports an error and returns nothing when a declared dependency is unavailable", :aggregate_failures do
      f = formula_with_dependencies("foo", "foo-1.0", "unavailable-dependency")

      expect { expect(f.runtime_dependencies).to be_empty }
        .to output("Error: Could not get runtime dependencies from #{f.path}!\n").to_stderr
    end
  end

  def install_with_runtime_dependencies(formula, *dependency_names)
    formula.prefix.mkpath
    tab = Tab.empty
    tab.tabfile = formula.prefix/AbstractTab::FILENAME
    tab.runtime_dependencies = dependency_names.map { |full_name| { "full_name" => full_name, "version" => "1.0" } }
    tab.write
  end

  describe "#runtime_formula_dependencies" do
    let(:f) { formula("foo", url: "foo-1.0") }

    before do
      install_with_runtime_dependencies(f, "dependency")
      allow(Formulary).to receive(:factory).with("dependency", any_args).and_raise(Homebrew::UntrustedTapError)
    end

    it "raises when a dependency's tap is untrusted" do
      expect { f.runtime_formula_dependencies }.to raise_error(Homebrew::UntrustedTapError)
    end

    it "skips a dependency whose tap is untrusted when stopping at untrusted taps" do
      expect(f.runtime_formula_dependencies(stop_at_untrusted: true)).to be_empty
    end
  end

  describe "#installed_runtime_formula_dependencies" do
    it "skips dependencies whose formulae are no longer available" do
      f = formula("foo", url: "foo-1.0")
      dependency = formula("dependency", url: "dependency-1.0")
      stub_formula_loader(dependency, "baz/qux/dependency", call_original: true)
      install_with_runtime_dependencies(f, "baz/qux/dependency", "removed-dependency")

      expect(f.installed_runtime_formula_dependencies).to eq([dependency])
    end
  end

  describe "#installed_runtime_dependency_names" do
    let(:f) do
      formula(url: "foo-1.0")
    end

    it "reads the names from the install receipt without their taps" do
      tab = instance_double(Tab, runtime_dependencies: [{ "full_name" => "homebrew/core/bar" }, {}])
      allow(f).to receive(:any_installed_keg).and_return(instance_double(Keg, tab:))

      expect(f.installed_runtime_dependency_names).to eq(["bar"])
    end

    it "falls back to the installed runtime dependencies for receipts without a list" do
      dependency = formula("bar", url: "bar-1.0")
      allow(f).to receive_messages(any_installed_keg: nil, installed_runtime_formula_dependencies: [dependency])

      expect(f.installed_runtime_dependency_names).to eq(["bar"])
    end
  end

  describe "#runtime_installed_formula_dependents" do
    let(:f) do
      formula(url: "foo-1.0")
    end
    let(:keg) { instance_double(Keg) }

    def installed_formula(name, dependency_names, keg: self.keg)
      installed = formula(name) do
        T.bind(self, T.class_of(Formula))
        url "#{name}-1.0"
      end
      allow(installed).to receive_messages(any_installed_keg: keg, runtime_dependencies: [],
                                           installed_runtime_dependency_names: dependency_names)
      installed
    end

    before { described_class.clear_cache }

    it "returns the installed formulae whose receipts list this formula" do
      dependent = installed_formula("bar", [f.name, "qux"])
      unrelated = installed_formula("baz", ["qux"])
      allow(described_class).to receive(:installed).and_return([dependent, unrelated])

      expect(f.runtime_installed_formula_dependents).to eq([dependent])
    end

    it "matches receipts that list this formula under an old name or an alias" do
      renamed = installed_formula("bar", ["oldname"])
      aliased = installed_formula("baz", ["alias"])
      allow(f).to receive_messages(oldnames: ["oldname"], aliases: ["alias"])
      allow(described_class).to receive(:installed).and_return([renamed, aliased])

      expect(f.runtime_installed_formula_dependents).to eq([renamed, aliased])
    end

    it "ignores formulae without an installed keg" do
      not_installed = installed_formula("bar", [f.name], keg: nil)
      allow(described_class).to receive(:installed).and_return([not_installed])

      expect(f.runtime_installed_formula_dependents).to be_empty
    end

    it "does not load a formula for each dependency", :aggregate_failures do
      dependent = installed_formula("bar", [f.name])
      allow(described_class).to receive(:installed).and_return([dependent])

      expect(Formulary).not_to receive(:resolve)
      expect(dependent).not_to receive(:installed_runtime_formula_dependencies)

      f.runtime_installed_formula_dependents
    end

    it "warns about a renamed dependency that has no rack under its old name" do
      dependent = installed_formula("bar", ["oldname"])
      allow(dependent).to receive(:runtime_dependencies).and_return([Dependency.new("oldname")])
      allow(described_class).to receive(:installed).and_return([dependent])

      expect(Formulary).to receive(:canonical_name).with("oldname").once.and_return("newname")

      f.runtime_installed_formula_dependents
    end

    it "does not look up a dependency that has a rack or a tap in its name" do
      (HOMEBREW_CELLAR/"qux").mkpath
      dependent = installed_formula("bar", ["qux", "quux"])
      allow(dependent).to receive(:runtime_dependencies)
        .and_return([Dependency.new("qux"), Dependency.new("user/tap/quux")])
      allow(described_class).to receive(:installed).and_return([dependent])

      expect(Formulary).not_to receive(:canonical_name)

      f.runtime_installed_formula_dependents
    end

    it "reads each install receipt once for several formulae", :aggregate_failures do
      other = formula("other", url: "other-1.0")
      dependent = installed_formula("bar", [f.name])
      allow(described_class).to receive(:installed).and_return([dependent])

      expect(dependent).to receive(:installed_runtime_dependency_names).once.and_return([f.name])

      expect(f.runtime_installed_formula_dependents).to eq([dependent])
      expect(other.runtime_installed_formula_dependents).to be_empty
    end
  end

  describe "#missing_dependencies" do
    let(:f) do
      formula("foo", url: "foo-1.0")
    end
    let(:keg) { instance_double(Keg) }

    before do
      allow(f).to receive(:any_installed_keg).and_return(keg)
    end

    it "returns empty when no keg is installed" do
      allow(f).to receive_messages(any_installed_keg:               nil,
                                   declared_runtime_dependencies:   [Dependency.new("baz")],
                                   undeclared_runtime_dependencies: [])
      expect(f.missing_dependencies).to be_empty
    end

    it "falls back to formula definitions when the tab has no runtime_dependencies data" do
      allow(f).to receive_messages(declared_runtime_dependencies:   [Dependency.new("baz")],
                                   undeclared_runtime_dependencies: [])
      allow(keg).to receive(:runtime_dependencies).and_return(nil)
      expect(f.missing_dependencies.map(&:name)).to eq(["baz"])
    end

    context "without runtime dependency data in the tab" do
      let(:untrusted_dependency) { "untrusted/tap/dependency" }

      let(:test_formula) do
        dependency_name = untrusted_dependency
        formula("foo") do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          depends_on dependency_name
        end
      end

      before do
        allow(test_formula).to receive(:any_installed_keg).and_return(keg)
        allow(keg).to receive_messages(runtime_dependencies: nil, find: [])
        allow(Homebrew::EnvConfig).to receive(:no_require_tap_trust?).and_return(false)
        allow(Homebrew::Trust).to receive(:trusted?).with(:formula, untrusted_dependency).and_return(false)
      end

      it "does not load untrusted dependencies", :aggregate_failures,
         :trust_store do
        expect(Formulary).not_to receive(:factory).with(untrusted_dependency, any_args)

        expect(test_formula.missing_dependencies(hide: ["dependency"]).map(&:name)).to eq([untrusted_dependency])
      end
    end

    def formula_with_untrusted_dependency(dependency_name)
      f = formula("foo", url: "foo-1.0") do
        T.bind(self, T.class_of(Formula))
        depends_on dependency_name
      end
      allow(f).to receive(:any_installed_keg).and_return(keg)
      allow(keg).to receive_messages(runtime_dependencies: nil, find: [])
      allow(Homebrew::EnvConfig).to receive(:no_require_tap_trust?).and_return(false)
      allow(Formulary).to receive(:loader_for).and_call_original
      f
    end

    context "with unqualified dependencies from untrusted taps" do
      let(:dependency_name) { "dependency" }

      let!(:test_formula) { formula_with_untrusted_dependency(dependency_name) }

      before do
        untrusted_tap = Tap.fetch("untrusted/tap")
        loader = instance_double(Formulary::FormulaLoader, name: dependency_name, tap: untrusted_tap)

        allow(Formulary).to receive(:loader_for).with(dependency_name, warn: false).and_return(loader)
        allow(Homebrew::Trust).to receive(:trusted?).with(:formula, "#{untrusted_tap}/#{dependency_name}")
                                                    .and_return(false)
      end

      it "does not expand the dependencies", :aggregate_failures, :trust_store do
        expect(Formulary).not_to receive(:factory).with(dependency_name, any_args)

        expect(test_formula.missing_dependencies(hide: [dependency_name]).map(&:name)).to eq([dependency_name])
      end
    end

    context "for untrusted aliases and respects hide" do
      let(:dependency_name) { "untrusted/tap/old" }

      let!(:test_formula) { formula_with_untrusted_dependency(dependency_name) }

      before do
        untrusted_tap = Tap.fetch("untrusted/tap")
        loader = instance_double(Formulary::FormulaLoader, name: "new", tap: untrusted_tap)

        allow(Formulary).to receive(:loader_for).with(dependency_name, any_args).and_return(loader)
        allow(Homebrew::Trust).to receive(:trusted?).with(:formula, "#{untrusted_tap}/new").and_return(false)
      end

      it "checks canonical names", :aggregate_failures, :trust_store do
        expect(Formulary).not_to receive(:factory).with(dependency_name, any_args)
        (HOMEBREW_CELLAR/"new").mkpath

        expect(test_formula.missing_dependencies.map(&:name)).to be_empty
        expect(test_formula.missing_dependencies(hide: ["old"]).map(&:name)).to eq([dependency_name])
        expect(test_formula.missing_dependencies(hide: ["new"]).map(&:name)).to eq([dependency_name])
      end
    end

    it "does not fall back to formula definitions when the tab has an empty runtime_dependencies list" do
      allow(f).to receive(:declared_runtime_dependencies).and_return([Dependency.new("baz")])
      allow(keg).to receive(:runtime_dependencies).and_return([])
      expect(f.missing_dependencies).to be_empty
    end

    it "returns empty when dep is present in cellar" do
      (HOMEBREW_CELLAR/"bar").mkpath
      allow(keg).to receive(:runtime_dependencies).and_return([{ "full_name" => "bar" }])
      expect(f.missing_dependencies).to be_empty
    end

    it "returns empty when dep is present as alias or oldname" do
      (HOMEBREW_CELLAR/"bar@2/2.0").mkpath
      (HOMEBREW_PREFIX/"opt").mkpath
      FileUtils.ln_sf HOMEBREW_CELLAR/"bar@2/2.0", HOMEBREW_PREFIX/"opt/bar"
      allow(keg).to receive(:runtime_dependencies).and_return([{ "full_name" => "bar" }])
      expect(f.missing_dependencies).to be_empty
    end

    it "returns dep when not present in cellar" do
      allow(keg).to receive(:runtime_dependencies).and_return([{ "full_name" => "baz" }])
      expect(f.missing_dependencies.map(&:name)).to eq(["baz"])
    end

    it "returns dep as missing when it is in the hide list, even if installed" do
      (HOMEBREW_CELLAR/"bar").mkpath
      allow(keg).to receive(:runtime_dependencies).and_return([{ "full_name" => "bar" }])
      expect(f.missing_dependencies(hide: ["bar"]).map(&:name)).to eq(["bar"])
    end

    it "matches tapnamed deps against base-name hide list" do
      (HOMEBREW_CELLAR/"wget").mkpath
      allow(keg).to receive(:runtime_dependencies).and_return([{ "full_name" => "homebrew/core/wget" }])
      expect(f.missing_dependencies(hide: ["wget"]).map(&:name)).to eq(["homebrew/core/wget"])
    end
  end

  describe "#missing_library_linkage" do
    let(:f) do
      formula("foo", url: "foo-1.0")
    end

    it "returns empty when no keg is installed" do
      allow(f).to receive(:any_installed_keg).and_return(nil)
      expect(f.missing_library_linkage).to eq([[], Set.new])
    end

    it "returns only the formula's own and orphan libraries, excluding dependency-owned ones" do
      keg = instance_double(Keg, directory?: true)
      allow(f).to receive(:any_installed_keg).and_return(keg)
      linkage_checker = instance_double(
        LinkageChecker,
        broken_deps:   { "foo" => ["libfoo.1.dylib"], "gmp" => ["libgmp.10.dylib"] },
        broken_dylibs: Set["liborphan.2.dylib"],
      )
      allow(LinkageChecker).to receive(:new).and_return(linkage_checker)
      expect(f.missing_library_linkage.first).to eq(["libfoo.1.dylib", "liborphan.2.dylib"])
    end

    it "returns the dependency names that own missing libraries, excluding the formula itself" do
      keg = instance_double(Keg, directory?: true)
      allow(f).to receive(:any_installed_keg).and_return(keg)
      linkage_checker = instance_double(
        LinkageChecker,
        broken_deps:   { "foo" => ["libfoo.1.dylib"], "gmp" => ["libgmp.10.dylib"] },
        broken_dylibs: Set.new,
      )
      allow(LinkageChecker).to receive(:new).and_return(linkage_checker)
      expect(f.missing_library_linkage.last).to eq(Set["gmp"])
    end
  end

  describe "#incompatible?" do
    it "is true when an architecture requirement isn't met" do
      allow(Hardware::CPU).to receive(:type).and_return(:arm)
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/example-1.0.tar.gz"
        depends_on arch: :x86_64
      end

      expect(f.incompatible?).to be(true)
    end

    it "ignores requirements that depend on more than the platform" do
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/example-1.0.tar.gz"
        depends_on xcode: "99.0"
      end

      expect(f.incompatible?).to be(false)
    end

    it "ignores requirements that are only needed to build" do
      allow(Hardware::CPU).to receive(:type).and_return(:arm)
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/example-1.0.tar.gz"
        depends_on arch: [:x86_64, :build]
      end

      expect(f.incompatible?).to be(false)
    end
  end

  context "with an optional Xcode requirement" do
    let(:dependency) { formula_with_dependencies("f1", "f1-1", xcode: ["1.0", :optional]) }

    let(:xcode) { XcodeRequirement.new(["1.0", :optional]) }

    let(:dependent) { formula_with_dependencies("f2", "f2-1", "f1") }

    before do
      # don't try to load/fetch gcc/glibc
      allow(DevelopmentTools).to receive_messages(needs_libc_formula?: false, needs_compiler_formula?: false)
      stub_formula_loader(dependency)
    end

    it "respects the selected build options", :aggregate_failures do
      expect(Set.new(dependency.recursive_requirements)).to eq(Set[])

      dependency.build = BuildOptions.new(Options.create(["--with-xcode"]), dependency.options)

      expect(Set.new(dependency.recursive_requirements)).to eq(Set[xcode])
    end

    it "includes optional requirements when requested recursively", :aggregate_failures do
      dependency.build = dependency.stable.build
      expect(Set.new(dependent.recursive_requirements)).to eq(Set[])
      expect(dependent.recursive_requirements { nil }.to_set).to eq(Set[xcode])
    end

    it "prunes requirements matching the filter" do
      dependency.build = dependency.stable.build
      requirements = dependent.recursive_requirements do |_dependent, requirement|
        next Dependable::PRUNE if requirement.is_a?(XcodeRequirement)
      end
      expect(Set.new(requirements)).to eq(Set[])
    end
  end

  describe "#to_hash" do
    let(:f1) do
      formula("foo", url: "foo-1.0") do
        T.bind(self, T.class_of(Formula))

        bottle { sha256 cellar: :any, Utils::Bottles.tag.to_sym => TEST_SHA256 }
      end
    end

    before { stub_formula_loader(f1) }

    specify "#to_hash", :aggregate_failures do
      h = f1.to_hash
      expect(h).to be_a(Hash)
      expect(h).to include({
        "name" => "foo", "full_name" => "foo", "tap" => "homebrew/core",
        "versions" => include("stable" => "1.0", "bottle" => be_truthy), "patches" => []
      })
    end
  end

  describe "#bottle_hash" do
    let(:f) do
      formula "foo" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"

        bottle do
          manifest_sha256 TEST_SHA256
          sha256 cellar: :any, Utils::Bottles.tag.to_sym => TEST_SHA256
        end
      end
    end

    specify "includes the manifest digest" do
      expect(f.bottle_hash["manifest_sha256"]).to eq(TEST_SHA256)
    end
  end

  it "includes existing and missing SBOM paths for each installed keg" do
    f = formula("foo", url: "foo-2.0")
    f.prefix("1.0").mkpath
    f.prefix("2.0").mkpath
    (f.prefix("2.0")/"sbom.spdx.json").write("{}")

    expect(f.to_hash["installed"].map { |keg| keg.values_at("version", "sbom") }).to eq([
      ["1.0", nil], ["2.0", (f.prefix("2.0")/"sbom.spdx.json").to_s]
    ])
  end

  describe "dependency serialisation" do
    let(:f) do
      formula "foo" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        depends_on "bar"
        depends_on "baz" => :no_linkage
        head do
          url "foo-HEAD"
          depends_on "qux" => [:test, :no_linkage]
        end
      end
    end

    specify "#to_hash dependencies" do
      stub_formula_loader(f)

      expect(f.to_hash).to include(
        "dependencies"            => ["bar", "baz"],
        "test_dependencies"       => [],
        "no_linkage_dependencies" => ["baz"],
        "head_dependencies"       => include("test_dependencies"       => ["qux"],
                                             "no_linkage_dependencies" => ["baz", "qux"]),
      )
    end

    specify "#to_hash uses_from_macos dependencies with their contexts and bounds" do
      uses_from_macos_formula = formula "foo" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        uses_from_macos "curl"
        uses_from_macos "libxml2" => :build
        uses_from_macos "zlib" => [:build, :test]
        uses_from_macos "expat", since: :sonoma
      end

      expect(uses_from_macos_formula.to_hash).to include(
        "uses_from_macos"        => ["curl", { "libxml2" => :build }, { "zlib" => [:build, :test] }, "expat"],
        "uses_from_macos_bounds" => [{}, {}, {}, { since: :sonoma }],
      )
    end
  end

  describe "dependency linkage declarations" do
    test_each([[[], [:test, :no_linkage]], [[:no_linkage], [:test]], [[], [:no_linkage]]]
                .flat_map { |tags| [tags, tags.reverse] }) do |(first_tags, second_tags)|
      context "with #{first_tags} then #{second_tags}" do
        let(:test_formula) do
          formula "foo" do
            T.bind(self, T.class_of(Formula))
            url "foo-1.0"
            depends_on "bar" => first_tags
            depends_on "bar" => second_tags
          end
        end

        it "rejects conflicting declarations" do
          expect { test_formula }
            .to raise_error(FormulaSpecificationError,
                            'foo: conflicting :no_linkage declarations for "bar" in the stable spec')
        end
      end
    end

    context "with matching declarations across roles" do
      let(:f) do
        formula "foo" do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          depends_on "bar" => :no_linkage
          depends_on "bar" => [:test, :no_linkage]
        end
      end

      it "allows the declarations" do
        expect(f.declared_deps.map(&:tags)).to eq([[:no_linkage], [:test, :no_linkage]])
      end
    end

    context "when validating declarations" do
      let(:f) do
        formula "foo" do
          T.bind(self, T.class_of(Formula))
          stable do
            url "foo-1.0"
            dependency_collector.add(Dependency.new("bar", [:build, :implicit]))
            depends_on "bar" => :no_linkage
          end
        end
      end

      it "ignores implicit dependencies" do
        expect(f.declared_deps.map(&:tags)).to eq([[:build, :implicit], [:no_linkage]])
      end
    end

    context "with different linkage declarations for stable and HEAD" do
      let(:f) do
        formula "foo" do
          T.bind(self, T.class_of(Formula))
          stable do
            url "foo-1.0"
            depends_on "bar"
          end
          head do
            url "foo-HEAD"
            depends_on "bar" => :no_linkage
          end
        end
      end

      it "accepts both declarations" do
        expect([f.stable&.declared_deps&.map(&:tags), f.head&.declared_deps&.map(&:tags)])
          .to eq([[[]], [[:no_linkage]]])
      end
    end

    context "with conflicting HEAD declarations" do
      let(:test_formula) do
        formula "foo" do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          depends_on "bar"
          head do
            url "foo-HEAD"
            depends_on "bar" => [:test, :no_linkage]
          end
        end
      end

      it "rejects the declarations while loading stable" do
        expect { test_formula }.to raise_error(FormulaSpecificationError,
                                               'foo: conflicting :no_linkage declarations for "bar" in the head spec')
      end
    end
  end

  describe "#to_hash patches" do
    before do
      allow_any_instance_of(LocalPatch).to receive(:contents).and_return("patch contents")
    end

    context "with patches in the stable spec and resources" do
      let(:f) do
        formula "foo" do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          patch { file "Patches/stable.diff" }
          resource "bar" do
            url "bar-1.0"
            patch { file "Patches/resource.diff" }
          end
          head do
            url "https://example.com/foo.git"
            patch { file "Patches/head.diff" }
            resource "baz" do
              url "baz-1.0"
              patch { file "Patches/head-resource.diff" }
            end
          end
        end
      end

      it "includes checksums for stable, HEAD and resource patch files" do
        checksum = Digest::SHA256.hexdigest("patch contents")
        names = %w[stable resource head head-resource]
        expect(f.to_hash["local_patch_checksums"]).to eq(names.to_h { |name| ["Patches/#{name}.diff", checksum] })
      end
    end

    shared_examples "an unreadable local patch" do |error|
      let(:f) do
        formula "foo" do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          patch { file "Patches/unreadable.diff" }
          patch { file "Patches/valid.diff" }
        end
      end

      before do
        allow(f.patchlist.fetch(0)).to receive(:contents).and_raise(error, "unreadable patch")
      end

      it "serialises checksums for the remaining patches" do
        expect(f.to_hash["local_patch_checksums"])
          .to eq("Patches/valid.diff" => Digest::SHA256.hexdigest("patch contents"))
      end

      it "warns about the omitted checksum" do
        expect { f.to_hash }.to output(%r{cannot checksum Patches/unreadable.diff}).to_stderr
      end

      it "rejects unreadable patches during API generation" do
        allow(described_class).to receive(:generating_hash?).and_return(true)

        expect { f.to_hash }.to raise_error(error, /unreadable patch/)
      end
    end

    it_behaves_like "an unreadable local patch", ArgumentError
    it_behaves_like "an unreadable local patch", Errno::EACCES

    context "with an external patch" do
      let(:f) do
        formula "foo" do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          patch do
            url "https://example.com/foo.diff"
            sha256 TEST_SHA256
          end
        end
      end

      it "serialises the patch" do
        expect(f.to_hash["patches"]).to eq([
          { "strip" => "p1", "url" => "https://example.com/foo.diff", "sha256" => TEST_SHA256 },
        ])
      end
    end

    context "with apply and directory" do
      let(:f) do
        formula "foo" do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          patch :p0 do
            url "https://example.com/patches.tar.gz"
            sha256 TEST_SHA256
            directory "src"
            apply "fix-a.patch", "fix-b.patch"
          end
        end
      end

      it "serialises an external patch" do
        expect(f.to_hash["patches"]).to eq([
          {
            "strip"     => "p0",
            "url"       => "https://example.com/patches.tar.gz",
            "sha256"    => TEST_SHA256,
            "apply"     => ["fix-a.patch", "fix-b.patch"],
            "directory" => "src",
          },
        ])
      end
    end

    context "with an embedded DATA patch" do
      let(:f) do
        formula "foo" do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          patch :p1, :DATA
        end
      end

      it "serialises the patch" do
        expect(f.to_hash["patches"]).to eq([{ "strip" => "p1", "data" => true }])
      end
    end

    context "with a string patch" do
      let(:f) do
        formula "foo" do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          patch :p2, "--- a\n+++ b\n"
        end
      end

      it "serialises the patch" do
        expect(f.to_hash["patches"]).to eq([{ "strip" => "p2", "data" => true }])
      end
    end

    context "with explicit resolves on an external patch" do
      let(:f) do
        formula "foo" do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          patch do
            url "https://example.com/foo.diff"
            sha256 TEST_SHA256
            type :cherry_pick
            resolves "CVE-2024-1111", "CVE-2024-2222"
          end
        end
      end

      it "serialises type and resolves" do
        expect(f.to_hash["patches"]).to eq([
          {
            "strip"    => "p1",
            "url"      => "https://example.com/foo.diff",
            "sha256"   => TEST_SHA256,
            "type"     => "cherry-pick",
            "resolves" => [
              { "type" => "security", "id" => "CVE-2024-1111" },
              { "type" => "security", "id" => "CVE-2024-2222" },
            ],
          },
        ])
      end
    end

    context "with resolves inferred from URL and apply paths" do
      let(:f) do
        formula "foo" do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          patch do
            url "https://example.com/debian.tar.xz"
            sha256 TEST_SHA256
            apply "patches/CVE-2024-1234.patch", "patches/cve-2024-5678.patch"
          end
        end
      end

      it "serialises the inferred resolves" do
        expect(f.to_hash["patches"].first["resolves"]).to eq([
          { "type" => "security", "id" => "CVE-2024-1234" },
          { "type" => "security", "id" => "CVE-2024-5678" },
        ])
      end
    end

    context "with the appropriate issue type" do
      let(:f) do
        formula "foo" do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          patch do
            url "https://example.com/foo.diff"
            sha256 TEST_SHA256
            resolves "CVE-2024-1234", "GHSA-xr7r-f8xq-vfvv", "https://github.com/foo/bar/issues/1"
          end
        end
      end

      it "serialises non-CVE resolves entries" do
        expect(f.to_hash["patches"].first["resolves"]).to eq([
          { "type" => "security", "id" => "CVE-2024-1234" },
          { "type" => "security", "id" => "GHSA-xr7r-f8xq-vfvv" },
          { "type" => "defect", "id" => "https://github.com/foo/bar/issues/1" },
        ])
      end
    end

    context "with a typed local file patch" do
      let(:f) do
        formula "foo" do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          patch do
            file "Patches/foo.diff"
            type :unofficial
          end
        end
      end

      it "serialises the type" do
        expect(f.to_hash["patches"]).to eq([{ "strip" => "p1", "file" => "Patches/foo.diff",
                                              "type" => "unofficial" }])
      end
    end

    context "with a local file patch" do
      let(:f) do
        formula "foo" do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          patch { file "Patches/foo.diff" }
        end
      end

      it "serialises the patch" do
        expect(f.to_hash["patches"]).to eq([{ "strip" => "p1", "file" => "Patches/foo.diff" }])
      end
    end
  end

  describe "#to_hash_with_variations", :needs_macos do
    let(:formula_path) { CoreTap.instance.new_formula_path("foo-variations") }
    let(:formula_content) do
      <<~RUBY
        class FooVariations < Formula
          url "file://#{TEST_FIXTURE_DIR}/tarballs/testball-0.1.tbz"
          sha256 TESTBALL_SHA256

          on_intel do
            depends_on "intel-formula"
          end

          on_sequoia do
            depends_on "sequoia-formula"
          end

          on_sonoma :or_older do
            depends_on "sonoma-or-older-formula"
          end

          on_linux do
            depends_on "linux-formula"
          end
        end
      RUBY
    end
    let(:expected_variations) do
      <<~JSON
        {
          "tahoe": {
            "dependencies": [
              "intel-formula"
            ]
          },
          "arm64_tahoe": {
            "dependencies": []
          },
          "sequoia": {
            "dependencies": [
              "intel-formula",
              "sequoia-formula"
            ]
          },
          "arm64_sequoia": {
            "dependencies": [
              "sequoia-formula"
            ]
          },
          "sonoma": {
            "dependencies": [
              "intel-formula",
              "sonoma-or-older-formula"
            ]
          },
          "ventura": {
            "dependencies": [
              "intel-formula",
              "sonoma-or-older-formula"
            ]
          },
          "x86_64_linux": {
            "dependencies": [
              "intel-formula",
              "linux-formula"
            ]
          },
          "arm64_linux": {
            "dependencies": [
              "linux-formula"
            ]
          }
        }
      JSON
    end

    before do
      # Use a more limited os list to shorten the variations hash
      os_list = [:tahoe, :sequoia, :sonoma, :ventura, :linux]
      valid_tags = os_list.product(OnSystem::ARCH_OPTIONS).map do |os, arch|
        Utils::Bottles::Tag.new(system: os, arch:)
      end
      stub_const("OnSystem::VALID_OS_ARCH_TAGS", valid_tags)

      # For consistency, always run on Tahoe and ARM
      allow(MacOS).to receive(:version).and_return(MacOSVersion.new("12"))
      allow(Hardware::CPU).to receive(:type).and_return(:arm)

      formula_path.dirname.mkpath
      formula_path.write formula_content
    end

    it "returns the correct variations hash" do
      h = Formulary.factory("foo-variations").to_hash_with_variations

      expect([h, JSON.pretty_generate(h["variations"])]).to match([be_a(Hash), eq(expected_variations.strip)])
    end

    it "includes compiler-dependent dependencies in system variations" do
      mktmpdir do |path|
        formula_path = path/"foo-compiler-variations.rb"
        formula_path.write <<~RUBY
          class FooCompilerVariations < Formula
            url "file://#{TEST_FIXTURE_DIR}/tarballs/testball-0.1.tbz"
            sha256 TESTBALL_SHA256

            if DevelopmentTools.clang_build_version >= Version.new("1600")
              depends_on "llvm" => :build
            end
          end
        RUBY
        stub_const("OnSystem::VALID_OS_ARCH_TAGS", [
          Utils::Bottles::Tag.new(system: :monterey, arch: :intel),
          Utils::Bottles::Tag.new(system: :sonoma, arch: :intel),
        ])

        hash = Homebrew::SimulateSystem.with(os: :monterey, arch: :intel) do
          Formulary.from_path(formula_path).to_hash_with_variations(include_compiler_variations: true)
        end

        expect([
          hash.fetch("build_dependencies"),
          hash.dig("variations", :sonoma, "build_dependencies"),
        ]).to eq([[], ["llvm"]])
      end
    end
  end

  describe "#to_hash_with_variations for formulae loaded from the API" do
    let(:f) { formula("foo", url: "foo-1.0") }

    it "returns the API's data with the local install status" do
      api_source = { "name" => "foo", "desc" => "From the API", "installed" => ["stale"], "variations" => {} }
      allow(f).to receive_messages(loaded_from_api?: true, api_source:)
      ENV.delete("HOMEBREW_NO_INSTALL_FROM_API")

      expect(f.to_hash_with_variations).to eq(
        "name"       => "foo",
        "desc"       => "From the API",
        "installed"  => [],
        "variations" => {},
        "linked_keg" => nil,
        "pinned"     => false,
        "outdated"   => false,
      )
    end

    it "is not supported for formulae loaded from the internal API" do
      allow(f).to receive(:loaded_from_internal_api?).and_return(true)

      expect { f.to_hash_with_variations }
        .to raise_error(UsageError, /Cannot call #to_hash_with_variations on formulae loaded from the internal API/)
    end
  end

  describe "#eligible_kegs_for_cleanup" do
    def setup_keg(prefix, versions = {})
      prefix.mkpath
      tab = Tab.empty
      tab.tabfile = prefix/AbstractTab::FILENAME
      tab.versions.merge!(versions)
      tab.write
    end

    context "for cleanup" do
      let(:formulae) do
        { "1.0" => 0, "0.2" => 1, "0.3" => 1, "0.1" => 2 }.to_h do |release, scheme|
          formula = Class.new(Testball) do
            version release
            version_scheme scheme
          end.new
          [release, formula]
        end
      end

      before do
        formulae.each_value do |f|
          f.brew { f.install }
          Tab.create(f, DevelopmentTools.default_compiler, :libcxx).write
        end
      end

      it "returns Kegs eligible", :aggregate_failures do
        expect(formulae.values).to all(be_latest_version_installed)
        eligible = formulae.fetch("0.3").eligible_kegs_for_cleanup.sort_by(&:version)
        expect(eligible).to eq(formulae.fetch_values("0.2", "1.0").map { |f| Keg.new(f.prefix) })
      end
    end

    context "with a pinned keg" do
      let!(:pinned) { Class.new(Testball) { version("0.1") }.new }

      let!(:outdated) { Class.new(Testball) { version("0.2") }.new }

      let!(:latest) { Class.new(Testball) { version("0.3") }.new }

      before do
        pinned.brew { pinned.install }
        pinned.pin
        outdated.brew { outdated.install }
        latest.brew { latest.install }
      end

      specify "with pinned Keg", :aggregate_failures do
        expect(pinned.prefix).to eq(Utils::Path.resolved_path(HOMEBREW_PINNED_KEGS/pinned.name))
        expect(pinned).to be_latest_version_installed
        expect(outdated).to be_latest_version_installed
        expect(latest).to be_latest_version_installed
        expect(latest.eligible_kegs_for_cleanup).to eq([Keg.new(outdated.prefix)])
      end
    end

    context "with an older linked keg" do
      let(:f2) { Class.new(Testball) { version("0.2") }.new }

      before do
        f1 = Class.new(Testball) { version("0.1") }.new
        f2

        f1.brew { f1.install }
        f2.brew { f2.install }
        HOMEBREW_LINKED_KEGS.mkpath
        FileUtils.ln_s f1.prefix, HOMEBREW_LINKED_KEGS/f1.name
      end

      specify "with an older linked Keg" do
        expect(f2.eligible_kegs_for_cleanup(quiet: true)).to be_empty
      end
    end

    specify "without the latest version installed and a single Keg" do
      f = Class.new(Testball) { version("0.2") }.new
      f.prefix("0.1").mkpath

      expect { f.eligible_kegs_for_cleanup }.not_to output.to_stderr
    end

    context "without the latest version installed" do
      let(:f) { Class.new(Testball) { version("0.3") }.new }

      before do
        %w[0.1 0.2].each { |version| setup_keg(f.prefix(version)) }
      end

      it "returns all but the newest Keg" do
        expect(f.eligible_kegs_for_cleanup).to eq([Keg.new(f.prefix("0.1"))])
      end

      it "warns about the Keg it keeps" do
        expect { f.eligible_kegs_for_cleanup }
          .to output(%r{Skipping .*/0\.2: most recent version 0\.3 not installed}).to_stderr
      end

      it "doesn't warn if pinned" do
        f.pin

        expect { f.eligible_kegs_for_cleanup }.not_to output.to_stderr
      end

      it "keeps an older linked Keg" do
        HOMEBREW_LINKED_KEGS.mkpath
        FileUtils.ln_s f.prefix("0.1"), HOMEBREW_LINKED_KEGS/f.name

        expect(f.eligible_kegs_for_cleanup(quiet: true)).to be_empty
      end

      it "keeps and warns about an older Keg that something still needs", :aggregate_failures do
        dependent = mktmpdir/"dependent"
        FileUtils.touch dependent
        (f.prefix("0.1")/Keg::KEEPME_FILE).write(dependent.to_s)

        expect { expect(f.eligible_kegs_for_cleanup).to be_empty }
          .to output(%r{Skipping .*/0\.1 as it is needed by #{Regexp.escape(dependent.to_s)}$}).to_stderr
      end
    end

    specify "without the latest version installed and a newer `version_scheme`" do
      f = Class.new(Testball) do
        version("0.1.1")
        version_scheme(1)
      end.new

      { "0.1" => 1, "0.2" => 0 }.each do |version, version_scheme|
        setup_keg(f.prefix(version), "version_scheme" => version_scheme)
      end

      expect(f.eligible_kegs_for_cleanup).to eq([Keg.new(f.prefix("0.2"))])
    end

    specify "without the latest version installed after a downgrade like `openssl@3` 3.6.5 to 3.5.9" do
      f = Class.new(Testball) do
        version("3.5.9")
        version_scheme(1)
      end.new
      %w[3.6.2 3.6.3 3.6.5].each { |version| setup_keg(f.prefix(version)) }

      expect(f.eligible_kegs_for_cleanup).to contain_exactly(Keg.new(f.prefix("3.6.2")), Keg.new(f.prefix("3.6.3")))
    end

    specify "without the latest version installed and outdated HEAD Kegs" do
      f = Class.new(Testball) do
        version("0.3")
        head("foo")
      end.new

      %w[0.1 0.2 HEAD-000000 HEAD-111111].each { |version| setup_keg(f.prefix(version), "stable" => "0.2") }

      expect(f.eligible_kegs_for_cleanup).to eq([Keg.new(f.prefix("0.1"))])
    end

    context "without the latest version installed and an incomplete newer Keg" do
      let(:f) { Class.new(Testball) { version("0.3") }.new }

      before do
        setup_keg(f.prefix("0.1"))
        f.prefix("0.2").mkpath
      end

      it "returns nothing" do
        expect(f.eligible_kegs_for_cleanup).to be_empty
      end

      it "doesn't warn" do
        expect { f.eligible_kegs_for_cleanup }.not_to output.to_stderr
      end
    end

    context "with HEAD installed" do
      let(:test_formula) do
        formula do
          T.bind(self, T.class_of(Formula))
          version("0.1")
          head("foo")
        end
      end

      before do
        ["0.0.1", "0.0.2", "0.1", "HEAD-000000", "HEAD-111111", "HEAD-111111_1"].each do |version|
          prefix = test_formula.prefix(version)
          prefix.mkpath
          tab = Tab.empty
          tab.tabfile = prefix/AbstractTab::FILENAME
          tab.source_modified_time = 1
          tab.write
        end
      end

      specify "uses the HEAD installation" do
        eligible_kegs = test_formula.installed_kegs - [Keg.new(test_formula.prefix("HEAD-111111_1")),
                                                       Keg.new(test_formula.prefix("0.1"))]
        expect(test_formula.eligible_kegs_for_cleanup.sort_by(&:version)).to eq(eligible_kegs.sort_by(&:version))
      end
    end
  end

  describe "#bottle" do
    let(:tag) { Utils::Bottles.tag }

    let(:test_formula) do
      bottle_tag = tag.to_sym
      formula "padded-bottle" do
        T.bind(self, T.class_of(Formula))
        url "padded-bottle-1.0"

        bottle { sha256 bottle_tag => "deadbeef" * 8 }
      end
    end

    let!(:bottle) { test_formula.bottle_for_tag(tag) }

    before do
      stub_const("HOMEBREW_PREFIX", Pathname("/short"))
      stub_const("HOMEBREW_CELLAR", HOMEBREW_PREFIX/"Cellar")
      allow(test_formula).to receive(:bottle_for_tag).with(tag).and_return(bottle)
    end

    it "selects a padded bottle using its tab metadata" do
      allow(bottle).to receive(:compatible_locations?).and_return(true)

      expect([test_formula.bottle, test_formula.bottled?]).to eq([bottle, true])
    end
  end

  describe "#pour_bottle?" do
    it "returns false if set to false" do
      f = formula "foo" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"

        def pour_bottle?
          false
        end
      end

      expect(f).not_to pour_bottle
    end

    it "returns true if set to true" do
      f = formula "foo" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"

        def pour_bottle?
          true
        end
      end

      expect(f).to pour_bottle
    end

    it "returns false if set to false via DSL" do
      f = formula "foo" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"

        pour_bottle? do
          reason "false reason"
          satisfy { var == etc }
        end
      end

      expect(f).not_to pour_bottle
    end

    it "returns true if set to true via DSL" do
      f = formula "foo" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"

        pour_bottle? do
          reason "true reason"
          satisfy { true }
        end
      end

      expect(f).to pour_bottle
    end

    it "returns false with `only_if: :clt_installed` on macOS", :needs_macos do
      # Pretend CLT is not installed
      allow(MacOS::CLT).to receive(:installed?).and_return(false)

      f = formula "foo" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"

        pour_bottle? only_if: :clt_installed
      end

      expect(f).not_to pour_bottle
    end

    it "returns true with `only_if: :clt_installed` on macOS", :needs_macos do
      # Pretend CLT is installed
      allow(MacOS::CLT).to receive(:installed?).and_return(true)

      f = formula "foo" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"

        pour_bottle? only_if: :clt_installed
      end

      expect(f).to pour_bottle
    end

    it "returns true with `only_if: :clt_installed` on Linux", :needs_linux do
      f = formula "foo" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"

        pour_bottle? only_if: :clt_installed
      end

      expect(f).to pour_bottle
    end

    it "only pours with `only_if: :default_prefix` when installed in the default prefix", :aggregate_failures do
      f = formula "foo" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"

        pour_bottle? only_if: :default_prefix
      end

      expect(f).not_to pour_bottle
      stub_const("Homebrew::DEFAULT_PREFIX", HOMEBREW_PREFIX.to_s)
      expect(f).to pour_bottle
    end

    it "throws an error if passed both a symbol and a block" do
      expect do
        formula "foo" do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"

          pour_bottle? only_if: :clt_installed do
            reason "true reason"
            satisfy { true }
          end
        end
      end.to raise_error(ArgumentError, "Do not pass both a preset condition and a block to `pour_bottle?`")
    end

    it "throws an error if passed an invalid symbol" do
      expect do
        formula "foo" do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"

          pour_bottle? only_if: :foo
        end
      end.to raise_error(ArgumentError, "Invalid preset `pour_bottle?` condition")
    end
  end

  describe "alias changes" do
    let(:f) do
      formula("formula_name", alias_path:) do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
    end

    let(:new_formula) do
      formula("new_formula_name", alias_path:) do
        T.bind(self, T.class_of(Formula))
        url "foo-1.1"
      end
    end

    let(:tab) { Tab.empty }
    let(:alias_name) { "bar" }
    let(:alias_path) { CoreTap.instance.alias_dir/alias_name }

    before do
      stub_formula_loader(f)
      stub_formula_loader(new_formula)
      allow(described_class).to receive(:installed).and_return([f])

      f.build = tab
      new_formula.build = tab
    end

    specify "alias changes when not installed with alias", :aggregate_failures do
      tab.source["path"] = Formulary.core_path(f.name).to_s

      expect(f.current_installed_alias_target).to be_nil
      expect(f.latest_formula).to eq(f)
      expect(f).not_to have_changed_installed_alias_target
      expect(f).not_to supersede_an_installed_formula
      expect(f).not_to have_changed_alias
      expect(f.old_installed_formulae).to be_empty
    end

    specify "alias changes when not changed", :aggregate_failures do
      tab.source["path"] = alias_path.to_s
      stub_formula_loader(f, alias_name)

      CoreTap.instance.alias_dir.mkpath
      FileUtils.ln_sf f.path, alias_path

      expect(f.current_installed_alias_target).to eq(f)
      expect(f.latest_formula).to eq(f)
      expect(f).not_to have_changed_installed_alias_target
      expect(f).not_to supersede_an_installed_formula
      expect(f).not_to have_changed_alias
      expect(f.old_installed_formulae).to be_empty
    end

    specify "alias changes when new alias target", :aggregate_failures do
      tab.source["path"] = alias_path.to_s
      stub_formula_loader(new_formula, alias_name)

      CoreTap.instance.alias_dir.mkpath
      FileUtils.ln_sf new_formula.path, alias_path

      expect(f.current_installed_alias_target).to eq(new_formula)
      expect(f.latest_formula).to eq(new_formula)
      expect(f).to have_changed_installed_alias_target
      expect(f).not_to supersede_an_installed_formula
      expect(f).to have_changed_alias
      expect(f.old_installed_formulae).to be_empty
    end

    specify "alias changes when old formulae installed", :aggregate_failures do
      tab.source["path"] = alias_path.to_s
      stub_formula_loader(new_formula, alias_name)

      CoreTap.instance.alias_dir.mkpath
      FileUtils.ln_sf new_formula.path, alias_path

      expect(new_formula.current_installed_alias_target).to eq(new_formula)
      expect(new_formula.latest_formula).to eq(new_formula)
      expect(new_formula).not_to have_changed_installed_alias_target
      expect(new_formula).to supersede_an_installed_formula
      expect(new_formula).to have_changed_alias
      expect(new_formula.old_installed_formulae).to eq([f])
    end
  end

  describe "#outdated_kegs" do
    def outdated_prefix = HOMEBREW_CELLAR/"#{f.name}/1.11"
    def same_prefix = HOMEBREW_CELLAR/"#{f.name}/1.20"
    def greater_prefix = HOMEBREW_CELLAR/"#{f.name}/1.21"
    def head_prefix = HOMEBREW_CELLAR/"#{f.name}/HEAD"
    def old_alias_target_prefix = HOMEBREW_CELLAR/"#{old_formula.name}/1.0"

    sig { returns(Formula) }
    let(:f) do
      formula do
        T.bind(self, T.class_of(Formula))
        url "foo"
        version "1.20"
      end
    end

    let(:old_formula) do
      formula "foo@1" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
    end

    let(:new_formula) do
      formula "foo@2" do
        T.bind(self, T.class_of(Formula))
        url "foo-2.0"
      end
    end

    def alias_path = CoreTap.instance.alias_dir/alias_name

    def alias_name = "bar"

    before do
      stub_formula_loader(f)
      stub_formula_loader(old_formula)
      stub_formula_loader(new_formula)
      # Another tap only owns a keg while it still provides the formula.
      write_test_file(Tap.fetch("second/tools").new_formula_path(f.name), "")
    end

    after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"second" }

    def setup_tab_for_prefix(prefix, options = {})
      prefix.mkpath

      keg = Keg.new(prefix)
      keg.optlink

      tab = Tab.empty
      tab.tabfile = prefix/AbstractTab::FILENAME
      tab.source["path"] = options[:path].to_s if options[:path]
      tab.source["tap"] = options[:tap] if options[:tap]
      tab.source["versions"] = options[:versions] if options[:versions]
      tab.source_modified_time = options[:source_modified_time].to_i
      tab.write unless options[:no_write]
      tab
    end

    example "greater different tap installed" do
      setup_tab_for_prefix(greater_prefix, tap: "user/repo")
      expect(f.outdated_kegs).to be_empty
    end

    test_each(["1.21", "HEAD"]) do |version|
      it "reports the tap's outdated keg in JSON when another tap's #{version} is linked" do
        f.tap = Tap.fetch("first/tools")
        setup_tab_for_prefix(outdated_prefix, tap: "first/tools")
        setup_tab_for_prefix(f.rack/version, tap: "second/tools")

        expect([f.outdated?, f.to_hash]).to match([
          false, a_hash_including("outdated" => true, "installed" => [a_hash_including("version" => "1.11")])
        ])
      end
    end

    it "reports an unlinked keg as outdated when another tap's keg is pinned" do
      f.tap = Tap.fetch("first/tools")
      setup_tab_for_prefix(same_prefix, tap: "first/tools")
      setup_tab_for_prefix(greater_prefix, tap: "second/tools")
      f.pin

      expect(f.to_hash).to include("outdated" => true, "pinned" => false)
    end

    example "greater same tap installed" do
      f.tap = CoreTap.instance
      setup_tab_for_prefix(greater_prefix, tap: "homebrew/core")
      expect(f.outdated_kegs).to be_empty
    end

    example "outdated different tap installed" do
      setup_tab_for_prefix(outdated_prefix, tap: "user/repo")
      expect(f.outdated_kegs).not_to be_empty
    end

    example "outdated same tap installed" do
      f.tap = CoreTap.instance
      setup_tab_for_prefix(outdated_prefix, tap: "homebrew/core")
      expect(f.outdated_kegs).not_to be_empty
    end

    example "outdated unlinked tap installed" do
      setup_tab_for_prefix(same_prefix)
      Keg.new(same_prefix).remove_opt_record
      expect(f.outdated_kegs).not_to be_empty
    end

    example "outdated follow alias and alias unchanged" do
      f.follow_installed_alias = true
      f.build = setup_tab_for_prefix(same_prefix, path: alias_path)
      stub_formula_loader(f, alias_name)
      expect(f.outdated_kegs).to be_empty
    end

    example "outdated follow alias and alias changed and new target not installed" do
      f.follow_installed_alias = true
      f.build = setup_tab_for_prefix(same_prefix, path: alias_path)
      stub_formula_loader(new_formula, alias_name)

      CoreTap.instance.alias_dir.mkpath
      FileUtils.ln_sf new_formula.path, alias_path

      expect(f.outdated_kegs).not_to be_empty
    end

    example "outdated follow alias and alias changed and new target installed" do
      f.follow_installed_alias = true
      f.build = setup_tab_for_prefix(same_prefix, path: alias_path)
      stub_formula_loader(new_formula, alias_name)
      setup_tab_for_prefix(new_formula.prefix)
      expect(f.outdated_kegs).to be_empty
    end

    example "outdated no follow alias and alias unchanged" do
      f.follow_installed_alias = false
      f.build = setup_tab_for_prefix(same_prefix, path: alias_path)
      stub_formula_loader(f, alias_name)
      expect(f.outdated_kegs).to be_empty
    end

    example "outdated no follow alias and alias changed" do
      f.follow_installed_alias = false
      f.build = setup_tab_for_prefix(same_prefix, path: alias_path)

      f2 = formula("foo@2", url: "foo-2.0")

      stub_formula_loader(f2, alias_path)
      expect(f.outdated_kegs).to be_empty
    end

    example "outdated old alias targets installed" do
      f = formula(alias_path:, url: "foo-1.0")

      tab = setup_tab_for_prefix(old_alias_target_prefix, path: alias_path)
      old_formula.build = tab
      allow(described_class).to receive(:installed).and_return([old_formula])

      CoreTap.instance.alias_dir.mkpath
      FileUtils.ln_sf f.path, alias_path

      expect(f.outdated_kegs).not_to be_empty
    end

    example "outdated old alias targets not installed" do
      f = formula(alias_path:, url: "foo-1.0")

      tab = setup_tab_for_prefix(old_alias_target_prefix, path: old_formula.path)
      old_formula.build = tab
      allow(described_class).to receive(:installed).and_return([old_formula])
      expect(f.outdated_kegs).to be_empty
    end

    example "outdated same head installed" do
      f.tap = CoreTap.instance
      setup_tab_for_prefix(head_prefix, tap: "homebrew/core")
      expect(f.outdated_kegs).to be_empty
    end

    example "outdated different head installed" do
      f.tap = CoreTap.instance
      setup_tab_for_prefix(head_prefix, tap: "user/repo")
      expect(f.outdated_kegs).to be_empty
    end

    describe ".clear_cache" do
      before do
        f.tap = CoreTap.instance
        setup_tab_for_prefix(outdated_prefix, tap: "homebrew/core")
        setup_tab_for_prefix(greater_prefix, tap: "user/repo")
      end

      example "outdated mixed taps greater version installed", :aggregate_failures do
        expect(f.outdated_kegs).to be_empty

        setup_tab_for_prefix(greater_prefix, tap: "homebrew/core")
        described_class.clear_cache

        expect(f.outdated_kegs).to be_empty
      end
    end

    context "with mixed taps and an outdated version" do
      before do
        f.tap = CoreTap.instance

        extra_outdated_prefix = HOMEBREW_CELLAR/f.name/"1.0"

        setup_tab_for_prefix(outdated_prefix)
        setup_tab_for_prefix(extra_outdated_prefix, tap: "homebrew/core")
        described_class.clear_cache
      end

      example "outdated mixed taps outdated version installed", :aggregate_failures do
        expect(f.outdated_kegs).not_to be_empty

        setup_tab_for_prefix(outdated_prefix, tap: "user/repo")
        described_class.clear_cache

        expect(f.outdated_kegs).not_to be_empty
      end
    end

    context "with the same version installed from a tap" do
      before do
        f.tap = CoreTap.instance
        setup_tab_for_prefix(same_prefix, tap: "homebrew/core")
      end

      example "outdated same version tap installed", :aggregate_failures do
        expect(f.outdated_kegs).to be_empty

        setup_tab_for_prefix(same_prefix, tap: "user/repo")
        described_class.clear_cache

        expect(f.outdated_kegs).to be_empty
      end
    end

    context "with an installed HEAD older than stable" do
      let!(:tab) { setup_tab_for_prefix(head_prefix, versions: { "stable" => "1.0" }) }

      example "outdated installed head less than stable", :aggregate_failures do
        expect(f.outdated_kegs).not_to be_empty

        tab.source["versions"] = { "stable" => f.version.to_s }
        tab.write
        described_class.clear_cache

        expect(f.outdated_kegs).to be_empty
      end
    end

    describe ":fetch_head" do
      let(:f) do
        repo = testball_repo
        formula "testball" do
          T.bind(self, T.class_of(Formula))
          url "foo"
          version "2.10"
          head "file://#{repo}", using: :git
        end
      end

      let(:testball_repo) do
        repo = HOMEBREW_PREFIX/"testball_repo"
        repo.mkdir
        repo.cd do
          FileUtils.touch "LICENSE"
          system("git", "-c", "init.defaultBranch=master", "init")
          system("git", "add", "--all")
          system("git", "commit", "-m", "Initial commit")
        end
        repo
      end

      let!(:tab_a) { setup_tab_for_prefix(head_prefix_a, versions: { "stable" => "1.0" }) }

      def head_prefix_a = HOMEBREW_CELLAR/"testball/HEAD"

      after { FileUtils.rm_r(testball_repo) if testball_repo.exist? }

      before do
        setup_tab_for_prefix(HOMEBREW_CELLAR/"testball/1.0")
        setup_tab_for_prefix(HOMEBREW_CELLAR/"testball/HEAD-aaaaaaa_1")
      end

      it "still reports an outdated HEAD after updating the recorded stable version", :aggregate_failures do
        expect(f.outdated_kegs(fetch_head: true)).not_to be_empty

        tab_a.source["versions"] = { "stable" => f.version.to_s }
        tab_a.write
        described_class.clear_cache
        expect(f.outdated_kegs(fetch_head: true)).not_to be_empty
      end

      it "recognises the current HEAD after caching an outdated commit", :aggregate_failures do
        FileUtils.rm_r(head_prefix_a)
        expect(f.outdated_kegs(fetch_head: true)).not_to be_empty

        setup_tab_for_prefix(HOMEBREW_CELLAR/"testball/HEAD-18a7103", source_modified_time: 1)
        described_class.clear_cache
        expect(f.outdated_kegs(fetch_head: true)).to be_empty
      end
    end

    describe "#mkdir" do
      it "creates intermediate directories", :aggregate_failures do
        dst = mktmpdir
        f.mkdir dst/"foo/bar/baz" do
          expect(dst/"foo/bar/baz").to exist, "foo/bar/baz was not created"
          expect(dst/"foo/bar/baz").to be_a_directory, "foo/bar/baz was not a directory structure"
        end
      end
    end

    describe "with changed version scheme" do
      let(:f) do
        formula "testball" do
          T.bind(self, T.class_of(Formula))
          url "foo"
          version "20141010"
          version_scheme 1
        end
      end

      example do
        prefix = HOMEBREW_CELLAR/"testball/0.1"
        setup_tab_for_prefix(prefix, versions: { "stable" => "0.1" })

        expect(f.outdated_kegs).not_to be_empty
      end
    end

    describe "with mixed version schemes" do
      let(:f) do
        formula "testball" do
          T.bind(self, T.class_of(Formula))
          url "foo"
          version "20141010"
          version_scheme 3
        end
      end

      before do
        prefix_a = HOMEBREW_CELLAR/"testball/20141009"
        setup_tab_for_prefix(prefix_a, versions: { "stable" => "20141009", "version_scheme" => 1 })

        prefix_b = HOMEBREW_CELLAR/"testball/2.14"
        setup_tab_for_prefix(prefix_b, versions: { "stable" => "2.14", "version_scheme" => 2 })
      end

      it "marks installations from earlier schemes as outdated" do
        expect(f.outdated_kegs).not_to be_empty
      end

      def install_current_scheme(version)
        described_class.clear_cache
        setup_tab_for_prefix(HOMEBREW_CELLAR/"testball"/version,
                             versions: { "stable" => "20141009", "version_scheme" => 3 })
      end

      it "compares versions with the current scheme", :aggregate_failures do
        install_current_scheme("20141009")
        expect(f.outdated_kegs).not_to be_empty
        install_current_scheme("20141011")
        expect(f.outdated_kegs).to be_empty
      end
    end

    describe "with version scheme" do
      let(:f) do
        formula "testball" do
          T.bind(self, T.class_of(Formula))
          url "foo"
          version "1.0"
          version_scheme 2
        end
      end

      it "checks the version scheme of a HEAD installation", :aggregate_failures do
        head_prefix = HOMEBREW_CELLAR/"testball/HEAD"

        setup_tab_for_prefix(head_prefix, versions: { "stable" => "1.0", "version_scheme" => 1 })
        expect(f.outdated_kegs).not_to be_empty

        described_class.clear_cache
        FileUtils.rm_r(head_prefix)

        setup_tab_for_prefix(head_prefix, versions: { "stable" => "1.0", "version_scheme" => 2 })
        expect(f.outdated_kegs).to be_empty
      end
    end
  end

  describe "#any_installed_version" do
    let(:f) do
      Class.new(Testball) do
        version "1.0"
        revision 1
      end.new
    end

    it "returns nil when not installed" do
      expect(f.any_installed_version).to be_nil
    end

    it "returns package version when installed" do
      f.brew { f.install }
      expect(f.any_installed_version).to eq(PkgVersion.parse("1.0_1"))
    end
  end

  describe "OS support" do
    context "with a nested software spec" do
      let(:scoped_formula) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/test-1.0.tar.gz"
          on_macos { stable { depends_on macos: :ventura } }
        end
      end

      it "preserves the enclosing OS block" do
        Homebrew::SimulateSystem.with(os: :tahoe) do
          expect(scoped_formula.supports_linux?).to be(true)
        end
      end
    end

    context "for API variations" do
      let(:f) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/test-1.0.tar.gz"
          head do
            url "https://brew.sh/test.git", branch: "main"
            on_macos { depends_on macos: :ventura }
          end
        end
      end

      it "detects platform blocks declared inside a software spec" do
        expect(f.on_system_blocks_exist?).to be(true)
      end
    end

    context "with a platform block inside a patch" do
      let(:f) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/test-1.0.tar.gz"
          patch do
            on_linux { file "Patches/linux.diff" }
          end
        end
      end

      it "detects the block for API variations" do
        expect(f.on_system_blocks_exist?).to be(true)
      end
    end

    context "with a platform block inside a resource" do
      let(:f) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/test-1.0.tar.gz"
          resource "foo" do
            on_linux { url "https://brew.sh/foo-1.0.tar.gz" }
          end
        end
      end

      it "detects the block for API variations" do
        expect(f.on_system_blocks_exist?).to be(true)
      end
    end

    context "with a macOS requirement inside an architecture block" do
      let(:arm_formula) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/test-1.0.tar.gz"
          on_arm { depends_on macos: :ventura }
        end
      end

      it "requires macOS" do
        Homebrew::SimulateSystem.with(os: :linux, arch: :arm) do
          expect(arm_formula.supports_linux?).to be(false)
        end
      end
    end

    context "with a nested architecture block" do
      let(:scoped_formula) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/test-1.0.tar.gz"
          on_macos do
            on_arm { depends_on "foo" }
            depends_on macos: :ventura
          end
        end
      end

      it "keeps later dependencies in the outer OS block" do
        Homebrew::SimulateSystem.with(os: :tahoe, arch: :arm) do
          expect(scoped_formula.supports_linux?).to be(true)
        end
      end
    end

    context "when macOS is required at the top level" do
      let(:f) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "foo"
          version "1.0"
          depends_on macos: :big_sur
        end
      end

      it "returns false for Linux" do
        expect(f.supports_linux?).to be false
      end
    end

    context "when macOS is required in an on_macos block" do
      let(:f) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "foo"
          version "1.0"
          on_macos { depends_on macos: :big_sur }
        end
      end

      it "returns true for Linux" do
        expect(f.supports_linux?).to be true
      end
    end

    context "when Linux is required at the top level" do
      let(:f) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "foo"
          version "1.0"
          depends_on :linux
        end
      end

      it "returns false for macOS" do
        expect(f).to have_attributes(supports_macos?: be(false), supports_linux?: be(true))
      end
    end

    context "with bare and versioned macOS requirements" do
      let(:test_formula) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "foo"
          version "1.0"
          depends_on :macos
          depends_on macos: :big_sur
        end
      end

      it "deprecates the combination" do
        expect { test_formula }
          .to raise_error(MethodDeprecatedError,
                          /`depends_on :macos` with `depends_on macos:` inside an `on_macos` block/)
      end
    end

    context "with duplicate bare macOS requirements" do
      let(:test_formula) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "foo"
          version "1.0"
          depends_on :macos
          depends_on :macos
        end
      end

      it "rejects the formula" do
        expect do
          test_formula
        end.to raise_error(ArgumentError,
                           "`depends_on :macos` cannot be combined with another macOS `depends_on`")
      end
    end

    context "with duplicate top-level Linux requirements" do
      let(:formula_class) do
        Class.new(Formula) do
          depends_on :linux
          depends_on :linux
        end
      end

      it "rejects the formula" do
        expect { formula_class }.to raise_error(ArgumentError, /Only a single 'depends_on linux' is allowed/)
      end
    end

    context "when maximum macOS is required at the top level" do
      let(:f) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "foo"
          version "1.0"
          depends_on maximum_macos: :tahoe
        end
      end

      it "returns false for Linux" do
        expect(f.supports_linux?).to be false
      end
    end

    context "with Linux then macOS requirements" do
      let(:test_formula) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "foo"
          version "1.0"
          depends_on :linux
          depends_on macos: :big_sur
        end
      end

      it "rejects the formula" do
        expect do
          test_formula
        end.to raise_error(ArgumentError, "`depends_on :linux` cannot be combined with `depends_on macos:`")
      end
    end

    context "with macOS then Linux requirements" do
      let(:test_formula) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "foo"
          version "1.0"
          depends_on macos: :big_sur
          depends_on :linux
        end
      end

      it "rejects the formula" do
        expect do
          test_formula
        end.to raise_error(ArgumentError, "`depends_on :linux` cannot be combined with `depends_on macos:`")
      end
    end
  end

  describe "#on_macos and #on_linux" do
    let(:f) do
      Class.new(Testball) do
        attr_reader :test

        def install
          T.bind(self, Formula)
          @test = 0
          on_macos do
            @test = 1
          end
          on_linux do
            @test = 2
          end
        end
      end.new
    end

    test_each_hash({ macos: 1, linux: 2 }) do |os, expected|
      it "only calls code within on_#{os}" do
        Homebrew::SimulateSystem.with(os:) do
          f.install
          expect(f.test).to eq(expected)
        end
      end
    end
  end

  describe "#on_system" do
    let(:f) do
      Class.new(Testball) do
        attr_reader :foo
        attr_reader :bar

        def install
          T.bind(self, Formula)
          @foo = 0
          @bar = 0
          on_system :linux, macos: :tahoe do
            @foo = 1
          end
          on_system :linux, macos: :sonoma_or_older do
            @bar = 1
          end
        end
      end.new
    end

    it "doesn't call code on Sequoia" do
      Homebrew::SimulateSystem.with os: :sequoia do
        f.install
        expect([f.foo, f.bar]).to all(eq(0))
      end
    end

    it "calls code on Linux" do
      Homebrew::SimulateSystem.with os: :linux do
        f.install
        expect([f.foo, f.bar]).to all(eq(1))
      end
    end

    it "calls code within `on_system :linux, macos: :tahoe` on Tahoe" do
      Homebrew::SimulateSystem.with os: :tahoe do
        f.install
        expect(f).to have_attributes(foo: 1, bar: 0)
      end
    end

    it "calls code within `on_system :linux, macos: :sonoma_or_older` on Sonoma" do
      Homebrew::SimulateSystem.with os: :sonoma do
        f.install
        expect(f).to have_attributes(foo: 0, bar: 1)
      end
    end

    it "calls code within `on_system :linux, macos: :sonoma_or_older` on Ventura" do
      Homebrew::SimulateSystem.with os: :ventura do
        f.install
        expect(f).to have_attributes(foo: 0, bar: 1)
      end
    end
  end

  describe "on_{os_version} blocks" do
    let(:f) do
      Class.new(Testball) do
        attr_reader :test

        def install
          T.bind(self, Formula)
          @test = 0
          on_sequoia :or_newer do
            @test = 1
          end
          on_sonoma do
            @test = 2
          end
          on_ventura :or_older do
            @test = 3
          end
        end
      end.new
    end

    it "only calls code within `on_sequoia`" do
      Homebrew::SimulateSystem.with os: :tahoe do
        f.install
        expect(f.test).to eq(1)
      end
    end

    it "only calls code within `on_sequoia :or_newer`" do
      Homebrew::SimulateSystem.with os: :sequoia do
        f.install
        expect(f.test).to eq(1)
      end
    end

    it "only calls code within `on_sonoma`" do
      Homebrew::SimulateSystem.with os: :sonoma do
        f.install
        expect(f.test).to eq(2)
      end
    end

    it "only calls code within `on_ventura`" do
      Homebrew::SimulateSystem.with os: :ventura do
        f.install
        expect(f.test).to eq(3)
      end
    end

    it "only calls code within `on_ventura :or_older`" do
      Homebrew::SimulateSystem.with os: :monterey do
        f.install
        expect(f.test).to eq(3)
      end
    end
  end

  describe "#on_arm" do
    before do
      allow(Hardware::CPU).to receive(:type).and_return(:arm)
    end

    let(:f) do
      Class.new(Testball) do
        attr_reader :test

        def install
          T.bind(self, Formula)
          @test = 0
          on_arm do
            @test = 1
          end
          on_intel do
            @test = 2
          end
        end
      end.new
    end

    it "only calls code within on_arm" do
      f.brew { f.install }
      expect(f.test).to eq(1)
    end
  end

  describe "#on_intel" do
    before do
      allow(Hardware::CPU).to receive(:type).and_return(:intel)
    end

    let(:f) do
      Class.new(Testball) do
        attr_reader :test

        def install
          T.bind(self, Formula)
          @test = 0
          on_arm do
            @test = 1
          end
          on_intel do
            @test = 2
          end
        end
      end.new
    end

    it "only calls code within on_intel" do
      f.brew { f.install }
      expect(f.test).to eq(2)
    end
  end

  describe "#generate_completions_from_executable" do
    let(:f) do
      Class.new(Testball) do
        def install
          T.bind(self, Formula)
          bin.mkpath
          (bin/"foo").write <<-EOF
            echo completion
          EOF

          FileUtils.chmod "+x", bin/"foo"

          generate_completions_from_executable(bin/"foo", "test", shells: [:bash, :zsh, :fish, :pwsh])
        end
      end.new
    end

    it "generates completion scripts" do
      f.brew { f.install }
      expect([
        f.bash_completion/"foo",
        f.zsh_completion/"_foo",
        f.fish_completion/"foo.fish",
        f.pwsh_completion/"_foo.ps1",
      ]).to all(be_a_file)
    end
  end

  describe "{allow,deny}_network_access" do
    actions = %w[allow deny].freeze
    test_each(PHASES.product(actions)) do |(phase, action)|
      it "can #{action} network access for #{phase}" do
        f = Class.new(Testball) do
          public_send(:"#{action}_network_access!", phase)
        end

        expect(f.network_access_allowed?(phase)).to be(action == "allow")
      end
    end

    test_each(actions) do |action|
      it "can #{action} network access for all phases" do
        f = Class.new(Testball) do
          public_send(:"#{action}_network_access!")
        end

        PHASES.each do |phase|
          expect(f.network_access_allowed?(phase)).to be(action == "allow")
        end
      end
    end

    it "denies network access for phases not explicitly allowed" do
      f = Class.new(Testball) do
        allow_network_access! [:build, :test]
      end

      expect(PHASES.to_h { |phase| [phase, f.network_access_allowed?(phase)] })
        .to eq(build: true, postinstall: false, test: true)
    end

    it "does not change network access when allowing an invalid phase", :aggregate_failures do
      f = Class.new(Testball)

      expect { f.allow_network_access! [:build, :foo] }.to raise_error(ArgumentError)
      expect(PHASES).to all(satisfy { |phase| f.network_access_allowed?(phase) })
    end
  end

  describe "#network_access_allowed?" do
    it "throws an error when passed an invalid symbol" do
      f = Testball.new
      expect { f.network_access_allowed?(:foo) }.to raise_error(ArgumentError)
    end

    it "prefers the environment to the formula's declarations", :aggregate_failures do
      f = Class.new(Testball) do
        deny_network_access! :build
        allow_network_access! :test
      end
      ENV["HOMEBREW_FORMULA_BUILD_NETWORK"] = "allow"
      ENV["HOMEBREW_FORMULA_TEST_NETWORK"] = "deny"

      expect(f.network_access_allowed?(:build)).to be(true)
      expect(f.network_access_allowed?(:test)).to be(false)
    end
  end

  describe "#specified_path" do
    let(:klass) do
      Class.new(described_class) do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/foo-1.0.tar.gz"
      end
    end

    let(:path) { Formulary.core_path("formula_name") }
    let(:spec) { :stable }
    let(:f) { klass.new("formula_name", path, spec) }

    context "when loading from a formula file" do
      it "returns the formula file path" do
        expect(f.specified_path).to eq(path)
      end
    end

    context "when loaded from an alias" do
      it "returns the alias path" do
        alias_path = CoreTap.instance.alias_dir/"baz@1"
        expect(klass.new("formula_name", path, spec, alias_path:).specified_path).to eq(alias_path)
      end
    end

    context "when loaded from the API" do
      before do
        allow(f).to receive(:loaded_from_api?).and_return(true)
      end

      it "returns the API path" do
        expect(f.specified_path).to eq(Homebrew::API::Formula.cached_json_file_path)
      end
    end

    context "when loaded from the internal API" do
      before do
        allow(f).to receive(:loaded_from_internal_api?).and_return(true)
      end

      it "returns the internal API path" do
        expect(f.specified_path).to eq(Homebrew::API::Internal.cached_packages_json_file_path)
      end
    end
  end

  describe "#conflicts_with" do
    it "can be given multiple formulae" do
      klass = Class.new(Formula) do
        conflicts_with "foo", "bar", "baz", because: "some reason"
      end
      expect(klass.conflicts.map { |c| [c.name, c.reason] }).to eq(%w[foo bar baz].zip(["some reason"] * 3))
    end

    it "can be given a cask and ignores it" do
      klass = Class.new(Formula) do
        conflicts_with cask: "foo"
      end
      expect(klass.conflicts).to be_empty
    end

    it "raises an error when not given a formula or cask" do
      expect do
        Class.new(Formula) do
          conflicts_with because: "some reason"
        end
      end.to raise_error(ArgumentError, /needs at least one formula or cask/)
    end
  end

  describe "#preserve_rpath" do
    it "defaults to false" do
      f = formula(url: "foo-1.0")

      expect(f.class.preserve_rpath?).to be(false)
    end

    it "can be enabled" do
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        preserve_rpath
      end

      expect(f.class.preserve_rpath?).to be(true)
    end

    it "can be explicitly disabled" do
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        preserve_rpath value: false
      end

      expect(f.class.preserve_rpath?).to be(false)
    end
  end

  describe "#deprecate! and #disable!" do
    let(:deprecation_date) { "2020-01-01" }
    let(:disable_date) { "2021-01-01" }

    context "with both dates provided in correct order" do
      let(:f) do
        deprecation_date_ = deprecation_date
        disable_date_ = disable_date
        formula "foo" do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          deprecate! date: deprecation_date_.to_s, because: :unmaintained
          disable! date: disable_date_.to_s, because: :unsupported
        end
      end

      it "is not deprecated before deprecation date" do
        allow(Date).to receive(:today).and_return(Date.parse(deprecation_date) - 1)
        expect(f).to have_attributes(
          deprecated?:        be(false),
          deprecation_reason: be_nil,
          disabled?:          be(false),
          disable_reason:     be_nil,
        )
      end

      it "is deprecated on deprecation date" do
        allow(Date).to receive(:today).and_return(Date.parse(deprecation_date))
        expect(f).to have_attributes(
          deprecated?:        be(true),
          deprecation_reason: be(:unmaintained),
          disabled?:          be(false),
          disable_reason:     be_nil,
        )
      end

      it "is disabled on disable date" do
        allow(Date).to receive(:today).and_return(Date.parse(disable_date))
        expect(f).to have_attributes(
          deprecated?:        be(true),
          deprecation_reason: be(:unmaintained),
          disabled?:          be(true),
          disable_reason:     be(:unsupported),
        )
      end
    end

    context "with both dates provided in incorrect order" do
      let(:f) do
        deprecation_date_ = deprecation_date
        disable_date_ = disable_date
        formula "foo" do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          disable! date: disable_date_.to_s, because: :unsupported
          deprecate! date: deprecation_date_.to_s, because: :unmaintained
        end
      end

      it "is not deprecated before deprecation date" do
        allow(Date).to receive(:today).and_return(Date.parse(deprecation_date) - 1)
        expect(f).to have_attributes(
          deprecated?:        be(false),
          deprecation_reason: be_nil,
          disabled?:          be(false),
          disable_reason:     be_nil,
        )
      end

      it "is deprecated on deprecation date" do
        allow(Date).to receive(:today).and_return(Date.parse(deprecation_date))
        expect(f).to have_attributes(
          deprecated?:        be(true),
          deprecation_reason: be(:unmaintained),
          disabled?:          be(false),
          disable_reason:     be_nil,
        )
      end

      it "is disabled on disable date" do
        allow(Date).to receive(:today).and_return(Date.parse(disable_date))
        expect(f).to have_attributes(
          deprecated?:        be(true),
          deprecation_reason: be(:unmaintained),
          disabled?:          be(true),
          disable_reason:     be(:unsupported),
        )
      end
    end

    context "with only disable date" do
      let(:f) do
        disable_date_ = disable_date
        formula("foo") do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          disable! date: disable_date_.to_s, because: :unsupported
        end
      end

      it "is deprecated before disable date" do
        allow(Date).to receive(:today).and_return(Date.parse(disable_date) << 12)
        expect(f).to have_attributes(
          deprecated?:        be(true),
          deprecation_reason: be(:unsupported),
          disabled?:          be(false),
          disable_reason:     be_nil,
        )
      end

      it "is disabled on disable date" do
        allow(Date).to receive(:today).and_return(Date.parse(disable_date))
        expect(f).to have_attributes(disabled?: be(true), disable_reason: be(:unsupported))
      end
    end
  end

  describe ".all" do
    it "skips formulas that raise FormulaSpecificationError", :aggregate_failures do
      allow(described_class).to receive_messages(core_names: ["testball"], tap_files: [])
      allow(Formulary).to receive(:factory).with("testball").and_raise(
        FormulaSpecificationError, "testball: formula requires at least a URL"
      )

      expect { described_class.all }.not_to raise_error
      expect(described_class.all).to eq([])
    end

    it "skips untrusted tap formulae when trust is enabled", :aggregate_failures do
      tap = Tap.fetch("thirdparty", "foo")
      formula_path = write_test_file(tap.formula_dir/"untrusted.rb", <<~RUBY)
        raise "untrusted formula evaluated"
      RUBY

      allow(described_class).to receive_messages(core_names: [], tap_files: [formula_path])
      expect(Formulary).not_to receive(:from_path).with(formula_path)

      expect { expect(described_class.all).to eq([]) }
        .to output(%r{Skipping thirdparty/foo because it is not trusted}).to_stderr
    ensure
      FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"thirdparty"
    end

    it "loads trusted formulae by default" do
      allow(described_class).to receive_messages(core_names: [], tap_files: [])

      expect(described_class.all).to eq([])
    end

    it "loads formulae from the files of trusted taps" do
      formula_path = write_test_file(Tap.fetch("homebrew", "foo").formula_dir/"tapped.rb", <<~RUBY)
        class Tapped < Formula
          url "https://brew.sh/tapped-1.0.tar.gz"
        end
      RUBY
      allow(described_class).to receive_messages(core_names: [], tap_files: [formula_path])

      expect(described_class.all.map(&:full_name)).to eq(["homebrew/foo/tapped"])
    end
  end

  describe "::names and ::aliases" do
    it "list tap formulae and aliases without their tap", :integration_test do
      tap = Tap.fetch("homebrew", "foo")
      formula_path = write_test_file(tap.formula_dir/"tapped.rb", <<~RUBY)
        class Tapped < Formula
          url "https://brew.sh/tapped-1.0.tar.gz"
        end
      RUBY
      tap.alias_dir.mkpath
      FileUtils.ln_s formula_path, tap.alias_dir/"tapped-alias"

      stdout, = ruby_script(TEST_FIXTURE_DIR/"scripts/formula_names.rb",
                            env: { "HOMEBREW_TEST_TMPDIR" => TEST_TMPDIR, "HOMEBREW_NO_INSTALL_FROM_API" => "1" })

      expect(JSON.parse(stdout)).to match("names" => include("tapped"), "aliases" => include("tapped-alias"))
    end
  end

  describe "#std_cabal_v2_args", :build_environment do
    let(:f) do
      formula(url: "foo-1.0")
    end

    it "allows changing the installation directory" do
      expect(f.std_cabal_v2_args(installdir: "/tmp/foo")).to include("--installdir=/tmp/foo")
    end

    it "excludes installation arguments when `installdir: false`" do
      expect(f.std_cabal_v2_args(installdir: false)).not_to include(a_string_starting_with("--install"))
    end

    it "includes flag for PIE on arm on Linux", :needs_linux do
      allow(Hardware::CPU).to receive(:arm?).and_return(true)
      expect(f.std_cabal_v2_args).to include("--ghc-option=-pie")
    end

    it "excludes flag for PIE on non-arm", :every_os do
      allow(Hardware::CPU).to receive(:arm?).and_return(false)
      expect(f.std_cabal_v2_args).not_to include("--ghc-option=-pie")
    end
  end

  describe "#std_cargo_fetch_args" do
    it "returns the standard dependency fetch arguments" do
      f = formula(url: "foo-1.0")
      expect(f.std_cargo_fetch_args).to eq(["--locked", "--target", "host-tuple"])
    end
  end

  describe "#std_cargo_args", :build_environment do
    before { allow(ENV).to receive(:make_jobs).and_return(10) }

    it "excludes `--offline` by default" do
      f = formula(url: "foo-1.0")
      expect(f.std_cargo_args).not_to include("--offline")
    end

    context "when formula has fetch phase" do
      let(:f) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          def fetch; end
        end
      end

      it "includes `--offline`" do
        expect(f.std_cargo_args).to include("--offline")
      end
    end

    it "includes a comma-separated list of features", :aggregate_failures do
      f = formula(url: "foo-1.0")

      expect(f.std_cargo_args(features: %w[foo bar])).to include("--features=foo,bar")
      expect(f.std_cargo_args(features: "foo")).to include("--features=foo")
    end
  end

  describe "#std_cmake_args" do
    let(:f) do
      formula(url: "foo-1.0")
    end

    it "installs into the formula's prefix and searches frameworks last by default" do
      expect(f.std_cmake_args).to include(
        "-DCMAKE_INSTALL_PREFIX=#{f.prefix}",
        "-DCMAKE_INSTALL_LIBDIR=lib",
        "-DCMAKE_FIND_FRAMEWORK=LAST",
      )
    end

    it "allows changing the install locations and framework search order" do
      args = f.std_cmake_args(install_prefix: f.libexec, install_libdir: "lib64", find_framework: "FIRST")

      expect(args).to include(
        "-DCMAKE_INSTALL_PREFIX=#{f.libexec}",
        "-DCMAKE_INSTALL_LIBDIR=lib64",
        "-DCMAKE_FIND_FRAMEWORK=FIRST",
      )
    end
  end

  describe "#std_configure_args" do
    let(:f) do
      formula(url: "foo-1.0")
    end

    it "installs into the formula's prefix by default" do
      expect(f.std_configure_args).to eq(%W[
        --disable-debug
        --disable-dependency-tracking
        --prefix=#{f.prefix}
        --libdir=#{f.lib}
      ])
    end

    it "resolves a relative library directory against the given prefix" do
      expect(f.std_configure_args(prefix: f.libexec, libdir: "lib64"))
        .to include("--prefix=#{f.libexec}", "--libdir=#{f.libexec}/lib64")
    end
  end

  describe "#std_meson_args" do
    let(:f) do
      formula(url: "foo-1.0")
    end

    it "installs a release build into the formula's prefix by default" do
      expect(f.std_meson_args)
        .to eq(["--prefix=#{f.prefix}", "--libdir=lib", "--buildtype=release", "--wrap-mode=nofallback"])
    end

    it "allows changing the install locations" do
      expect(f.std_meson_args(prefix: f.libexec, libdir: "lib64"))
        .to include("--prefix=#{f.libexec}", "--libdir=lib64")
    end
  end

  describe "#std_npm_args" do
    let(:f) do
      formula(url: "foo-1.0")
    end

    it "requests a global install into libexec without scripts by default" do
      allow(Language::Node).to receive(:std_npm_install_args).with(f.libexec, ignore_scripts: true)
                                                             .and_return(["--global"])

      expect(f.std_npm_args).to eq(["--global"])
    end

    it "requests a local install when given no prefix" do
      allow(Language::Node).to receive(:local_npm_install_args).with(ignore_scripts: false).and_return(["--local"])

      expect(f.std_npm_args(prefix: false, ignore_scripts: false)).to eq(["--local"])
    end
  end

  shared_context "with a Go formula" do
    let(:f) do
      formula(url: "https://brew.sh/foo-1.0.tar.gz")
    end
  end

  describe "#std_go_args", :build_environment do
    include_context "with a Go formula"

    it "defaults to stripping binaries", :aggregate_failures do
      expect(f.std_go_args).to include("-ldflags=-s -w")

      ldflags = "-X main.version=1.0.0"
      expect(f.std_go_args(ldflags:)).to include("-ldflags=-s -w #{ldflags}")
    end

    it "does not strip binaries when building with debug symbols", :aggregate_failures do
      allow(ENV).to receive(:debug_symbols?).and_return(true)
      expect(f.std_go_args).not_to include(a_string_starting_with("-ldflags"))

      ldflags = "-X main.version=1.0.0"
      expect(f.std_go_args(ldflags:)).to include("-ldflags=#{ldflags}")
    end

    it "raises an error when provided an invalid ldflags symbol" do
      expect { f.std_go_args(ldflags: :foo) }.to raise_error(ArgumentError, "Invalid ldflags: :foo")
    end

    it "includes a comma-separated list of input tags" do
      expect(f.std_go_args(tags: %w[foo bar baz])).to include("-tags=foo,bar,baz")
    end

    it "includes a space-separated list of compiler flags" do
      expect(f.std_go_args(gcflags: ["all=-N", "-l"])).to include("-gcflags=all=-N -l")
    end
  end

  describe "#std_go_args with `ldflags: :goreleaser`", :build_environment do
    subject(:std_go_args) { f.std_go_args(ldflags: :goreleaser) }

    include_context "with a Go formula"

    let(:built_by) { "Homebrew" }
    let(:commit) { built_by }
    let(:date) { "2026-01-01T12:00:00Z" }
    let(:expected_ldflags) do
      "-s -w " \
        "-X 'main.version=1.0' " \
        "-X 'main.commit=#{commit}' " \
        "-X 'main.date=#{date}' " \
        "-X 'main.builtBy=#{built_by}'"
    end

    before do
      allow(f).to receive_messages(time: Time.parse(date), cached_download: Pathname("/tmp/foo-1.0.tar.gz"))
      allow(Utils::Git).to receive(:get_tar_commit_id).and_return(nil)
    end

    context "when url has a git revision" do
      let(:commit) { "f5e00e485e7aa4c5baa20355b27e3b84a6912790" }
      let(:f) do
        commit_ = commit
        formula do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/foo.git", tag: "1.0", revision: commit_.to_s
        end
      end

      before do
        allow(f).to receive(:cached_download).and_return(Pathname("/tmp/foo--git"))
      end

      it "uses it for main.commit" do
        expect(std_go_args).to include("-ldflags=#{expected_ldflags}")
      end
    end

    context "when url is tarball with extractable commit" do
      let(:commit) { "f5e00e485e7aa4c5baa20355b27e3b84a6912790" }

      before do
        allow(Utils::Git).to receive(:get_tar_commit_id).with(Pathname("/tmp/foo-1.0.tar.gz")).and_return(commit)
      end

      it "uses it for main.commit" do
        expect(std_go_args).to include("-ldflags=#{expected_ldflags}")
      end
    end

    context "when in a git repository" do
      let(:buildpath) { mktmpdir }
      let(:commit) { Utils.popen_read("git", "-C", buildpath, "rev-parse", "HEAD").chomp }

      before do
        allow(f).to receive_messages(buildpath: buildpath, cached_download: Pathname("/tmp/foo--git"))

        buildpath.cd do
          FileUtils.touch "LICENSE"
          system "git", "init"
          system "git", "add", "--all"
          system "git", "commit", "-m", "Initial commit"
        end
      end

      it "uses git commit for main.commit" do
        expect(std_go_args).to include("-ldflags=#{expected_ldflags}")
      end
    end

    context "when not in a git repository and tap is available" do
      let(:built_by) { "someone" }

      before { allow(f).to receive(:tap).and_return(Tap.fetch(built_by, "repo")) }

      it "uses tap user for main.commit" do
        expect(std_go_args).to include("-ldflags=#{expected_ldflags}")
      end
    end

    it "uses Homebrew for main.commit when not in a git repository and tap is not available" do
      allow(f).to receive(:tap).and_return(nil)

      expect(std_go_args).to include("-ldflags=#{expected_ldflags}")
    end
  end

  describe "#std_pip_args" do
    let(:f) do
      formula(url: "foo-1.0")
    end

    it "filters packages uploaded within the last day" do
      expect(f.std_pip_args).to include("--uploaded-prior-to=P1D")
    end

    it "filters packages uploaded within the day before the pinned time" do
      ENV["HOMEBREW_RELEASE_COOLDOWN_NOW"] = "2026-04-04T12:00:00Z"

      expect(f.std_pip_args).to include("--uploaded-prior-to=2026-04-03T12:00:00Z")
    end
  end

  describe "#std_shards_args", :build_environment do
    subject(:args) { f.std_shards_args }

    let(:f) do
      formula(url: "foo-1.0")
    end

    it "sets expected defaults" do
      expect(args).to contain_exactly("--production", "--release", "--no-debug")
    end

    it "allows enabling debug symbols" do
      allow(ENV).to receive(:debug_symbols?).and_return(true)
      expect(args).to contain_exactly("--production", "--release", "--debug")
    end
  end

  describe "#std_swift_args", :build_environment do
    let(:f) do
      formula(url: "foo-1.0")
    end

    it "allows controlling parallel jobs" do
      allow(ENV).to receive(:make_jobs).and_return(5)
      expect(f.std_swift_args.join(" ")).to include("--jobs 5")
    end

    it "uses the native build system" do
      expect(f.std_swift_args.each_cons(2)).to include(["--build-system", "native"])
    end

    it "disables non-writable sandbox path on macOS", :needs_macos do
      expect(f.std_swift_args).to include("--disable-sandbox")
    end

    it "includes override for ld shim on Linux", :needs_linux do
      expect(f.std_swift_args).to include("-use-ld=ld")
    end
  end

  describe "#std_zig_args", :build_environment do
    let(:f) do
      formula(url: "foo-1.0")
    end

    it "raises an error when provided an unknown release mode" do
      expect { f.std_zig_args(release_mode: :test) }.to raise_error(ArgumentError)
    end

    it "includes equivalent Zig CPU for known target arch" do
      allow(ENV).to receive(:effective_arch).and_return(:arm_vortex_tempest)
      expect(f.std_zig_args).to include("-Dcpu=apple_m1")
    end

    it "allows overriding Zig CPU", :every_os do
      expect(f.std_zig_args(cpu: :generic)).to include("-Dcpu=generic")
    end
  end

  describe "#common_sandbox_env" do
    let(:f) do
      formula(url: "foo-1.0")
    end

    it "sets Bundler cooldown for RubyGems dependencies" do
      expect(f.common_sandbox_env(mktmpdir)[:BUNDLE_COOLDOWN]).to eq("1")
    end

    it "uses the phase home and Homebrew temporary directory" do
      home = mktmpdir

      expect(f.common_sandbox_env(home)).to include(
        HOME:          home.to_s,
        TMPDIR:        HOMEBREW_TEMP.to_s,
        TEMP:          HOMEBREW_TEMP.to_s,
        TMP:           HOMEBREW_TEMP.to_s,
        _JAVA_OPTIONS: a_string_starting_with(
          "-Duser.home=#{Homebrew::PackageManagerCache.path("java_cache")} -Djava.io.tmpdir=#{HOMEBREW_TEMP}",
        ),
      )
    end

    it "sets the Java temporary directory without cache options" do
      allow(Homebrew::PackageManagerCache).to receive(:env).and_return({})

      expect(f.common_sandbox_env(mktmpdir)[:_JAVA_OPTIONS]).to start_with("-Djava.io.tmpdir=#{HOMEBREW_TEMP}")
    end

    it "does not set options for the java launcher" do
      expect(f.common_sandbox_env(mktmpdir)).not_to have_key(:JDK_JAVA_OPTIONS)
    end

    it "sets Cargo cooldown for registry dependencies" do
      expect(f.common_sandbox_env(mktmpdir)[:CARGO_REGISTRY_GLOBAL_MIN_PUBLISH_AGE]).to eq("1 day")
    end

    it "does not enable unstable Cargo features" do
      expect(f.common_sandbox_env(mktmpdir).keys & [
        :CARGO_UNSTABLE_MIN_PUBLISH_AGE,
        :RUSTC_BOOTSTRAP,
      ]).to be_empty
    end

    it "prevents build tools from reading user configuration" do
      home = mktmpdir

      expect(f.common_sandbox_env(home)).to include(
        GIT_CONFIG_GLOBAL:     Utils::Git.no_global_config_file,
        GIT_TERMINAL_PROMPT:   "0",
        GOENV:                 "off",
        NPM_CONFIG_USERCONFIG: File::NULL,
        PIP_CONFIG_FILE:       File::NULL,
        XDG_CONFIG_HOME:       (home/".config").to_s,
      )
    end
  end

  describe "#xcodebuild", :build_environment do
    let(:f) { formula(url: "foo-1.0") }

    it "reserves space for longer install names without replacing project flags" do
      expect(f).to receive(:system).with("xcodebuild", "LD_FLAGS=$(inherited) -Wl,-headerpad_max_install_names",
                                         "-target", "foo")

      f.xcodebuild "-target", "foo"
    end

    it "keeps the formula's linker flags when adding header padding" do
      expect(f).to receive(:system).with("xcodebuild", "LD_FLAGS=$(inherited) -Wl,-headerpad_max_install_names",
                                         "OTHER_LDFLAGS=-all_load")

      f.xcodebuild "OTHER_LDFLAGS=-all_load"
    end

    test_each(["-create-xcframework", :"-create-xcframework", Pathname("-create-xcframework")]) do |flag|
      it "omits build settings when packaging an XCFramework with a #{flag.class} flag" do
        expect(f).to receive(:system).with("xcodebuild", flag, "-framework", "foo.framework")

        f.xcodebuild flag, "-framework", "foo.framework"
      end
    end

    it "runs without the compiler environment variables and restores them afterwards", :aggregate_failures do
      ENV["CC"] = "formula_spec-cc"
      compiler_during_build = T.let("unset", T.nilable(String))
      allow(f).to receive(:system).with("xcodebuild", any_args) { compiler_during_build = ENV.fetch("CC", nil) }

      f.xcodebuild("-version")

      expect(compiler_during_build).to be_nil
      expect(ENV.fetch("CC")).to eq("formula_spec-cc")
    end
  end

  describe "#logged_build_options" do
    let(:f) { formula("foo", url: "foo-1.0") }

    before { f.logs.mkpath }

    it "returns the options logged for the formula" do
      f.build_options_log.write("foo --with-bar --HEAD\n")

      expect(f.logged_build_options).to eq(["--with-bar", "--HEAD"])
    end

    it "ignores options logged for another formula with the same short name" do
      f.build_options_log.write("user/repo/foo --with-bar\n")

      expect(f.logged_build_options).to be_empty
    end
  end

  describe "#active_log_prefix" do
    it "is the log type in effect, if any", :aggregate_failures do
      f = formula(url: "foo-1.0")

      expect(f.active_log_prefix).to eq("")
      expect(f.with_logging("test") { f.active_log_prefix }).to eq("test.")
    end
  end

  describe "#selective_patch" do
    let(:f) do
      formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"

        patch :DATA
        patch do
          url "https://brew.sh/fix.patch"
        end
      end
    end

    it "applies only the embedded patches when asked for DATA patches", :aggregate_failures do
      data_patch, external_patch = f.patchlist
      expect(data_patch).to receive(:apply)
      expect(external_patch).not_to receive(:apply)

      expect { f.selective_patch(is_data: true) }.to output("==> Applying DATA patches\n").to_stdout
    end

    it "applies only the other patches by default", :aggregate_failures do
      data_patch, external_patch = f.patchlist
      expect(data_patch).not_to receive(:apply)
      expect(external_patch).to receive(:apply)

      expect { f.selective_patch }.to output("==> Applying non-DATA patches\n").to_stdout
    end

    it "does nothing for a formula without patches" do
      expect { formula(url: "foo-1.0").selective_patch }.not_to output.to_stdout
    end
  end

  describe "#brew" do
    it "keeps the build system logs left in the staged source", :aggregate_failures do
      f = Testball.new

      f.brew do
        Pathname("config.log").write("configure output")
        Pathname("build").mkpath
        Pathname("build/CMakeCache.txt").write("cmake cache")
      end

      expect((f.logs/"config.log").read).to eq("configure output")
      expect((f.logs/"build/CMakeCache.txt").read).to eq("cmake cache")
    end
  end

  describe "#lock" do
    let(:f) { formula("newname", url: "foo-1.0") }

    before do
      f.oldnames = ["oldname", "unmigrated-oldname"]
      f.rack.mkpath
      FileUtils.ln_s f.rack, HOMEBREW_CELLAR/"oldname"
      (HOMEBREW_CELLAR/"unmigrated-oldname").mkpath
    end

    after { f.unlock }

    it "also locks old names whose racks were migrated to the formula's rack", :aggregate_failures do
      f.lock

      expect { FormulaLock.new("newname").lock }.to raise_error(OperationInProgressError)
      expect { FormulaLock.new("oldname").lock }.to raise_error(OperationInProgressError)
    end

    it "does not lock old names that still have their own rack" do
      f.lock
      unmigrated_lock = FormulaLock.new("unmigrated-oldname")

      expect { unmigrated_lock.lock }.not_to raise_error
    ensure
      unmigrated_lock&.unlock
    end
  end

  describe "#rpath" do
    let(:f) { formula(url: "foo-1.0") }

    it "is the path from the source to the target relative to the loader", :aggregate_failures do
      expect(f.rpath).to eq("#{f.loader_path}/../lib")
      expect(f.rpath(source: f.libexec/"bin")).to eq("#{f.loader_path}/../../lib")
      expect(f.rpath(target: f.frameworks)).to eq("#{f.loader_path}/../Frameworks")
    end

    it "rejects targets outside the Homebrew prefix" do
      expect { f.rpath(target: Pathname("/formula_spec/lib")) }
        .to raise_error(RuntimeError, /should only be used for paths inside `\$HOMEBREW_PREFIX`/)
    end
  end

  describe "#time" do
    let(:f) { formula(url: "foo-1.0") }

    it "is the reproducible build time when one is set" do
      ENV["SOURCE_DATE_EPOCH"] = "1700000000"

      expect(f.time).to eq(Time.utc(2023, 11, 14, 22, 13, 20))
    end

    it "is the current time in UTC otherwise" do
      ENV.delete("SOURCE_DATE_EPOCH")

      expect(f.time).to be_within(60).of(Time.now).and have_attributes(utc?: true)
    end
  end

  describe "#deuniversalize_machos", :needs_macos do
    let(:f) { formula(url: "foo-1.0") }

    def binary_copy(fixture_name)
      binary = mktmpdir/fixture_name
      FileUtils.cp TEST_FIXTURE_DIR/"mach"/fixture_name, binary
      binary
    end

    it "reports and raises for a binary that is not universal", :aggregate_failures do
      thin_binary = binary_copy("x86_64.dylib")

      expect { expect { f.deuniversalize_machos(thin_binary) }.to raise_error(MachO::MachOBinaryError) }
        .to output(/#{Regexp.escape(thin_binary.to_s)} is not a universal binary/).to_stderr
    end

    it "reports and raises for a universal binary without a slice for this architecture", :aggregate_failures do
      allow(Hardware::CPU).to receive(:arch).and_return(:ppc)
      universal_binary = binary_copy("fat.dylib")

      expect { expect { f.deuniversalize_machos(universal_binary) }.to raise_error(NoMethodError) }
        .to output(/#{Regexp.escape(universal_binary.to_s)} does not contain an ppc slice/).to_stderr
    end
  end

  describe "::racks" do
    it "is empty when the Cellar does not exist" do
      FileUtils.rm_rf HOMEBREW_CELLAR

      expect(described_class.racks).to be_empty
    end
  end

  describe "#print_tap_action" do
    let(:f) { formula("bar", tap: Tap.fetch("homebrew", "foo"), url: "bar-1.0") }

    it "announces the tap that a formula is installed from" do
      expect { f.print_tap_action }.to output("==> Installing bar from homebrew/foo\n").to_stdout
    end

    it "announces the given action" do
      expect { f.print_tap_action(verb: "Fetching") }.to output("==> Fetching bar from homebrew/foo\n").to_stdout
    end

    it "prints nothing for a core formula" do
      expect { formula("bar", url: "bar-1.0").print_tap_action }.not_to output.to_stdout
    end
  end

  describe "#valid_platform?" do
    it "is only true on Linux for a formula that depends on it", :every_os do
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        depends_on :linux
      end

      expect(f.valid_platform?).to be(OS.linux?)
    end
  end

  describe "#system", :fork_coverage do
    let(:f) { formula(url: "foo-1.0") }
    let(:tool_dir) { mktmpdir }

    # Commands run by `system` inherit the real `PATH`, so the tools are added to it before `ENV`
    # is replaced with a copy that has the build environment helpers, as `:build_environment` does.
    # Those commands write to the real standard output, so it is captured `from_any_process`.
    before do
      ENV["PATH"] = PATH.new(tool_dir, ENV.fetch("PATH")).to_s
      stub_const("ENV", ENV.to_hash.extend(EnvActivation))
      ENV.activate_extensions!
    end

    def write_tool(name, script = "", directory: tool_dir)
      tool = directory/name
      tool.write("#!/bin/sh\n#{script}\n")
      tool.chmod 0755
    end

    it "announces the command and logs its output instead of printing it", :aggregate_failures do
      write_tool("make", 'echo "made $1"')

      expect { f.system("make", "install") }.to output("==> make install\n").to_stdout_from_any_process
      expect((f.logs/"01.make.log").read).to end_with("\n\nmake\ninstall\n\nmade install\n")
    end

    it "numbers the logs and prefixes them with the log type in effect" do
      write_tool("make")

      f.system("make")
      f.with_logging("test") { f.system("make", "check") }

      expect(f.logs.children.map { |log| log.basename.to_s }).to contain_exactly("01.make.log", "test.02.make.log")
    end

    it "leaves the standard configure arguments out of the announcement" do
      mktmpdir.cd do
        write_tool("configure", directory: Pathname.pwd)

        expect { f.system("./configure", *f.std_configure_args, "--enable-foo") }
          .to output("==> ./configure --enable-foo\n").to_stdout_from_any_process
      end
    end

    test_each_hash({
      "cabal"      => :std_cabal_v2_args,
      "cargo"      => :std_cargo_args,
      "cmake"      => :std_cmake_args,
      "go"         => :std_go_args,
      "meson"      => :std_meson_args,
      "python3.14" => :std_pip_args,
      "zig"        => :std_zig_args,
    }) do |tool, std_args|
      it "leaves the standard #{tool} arguments out of the announcement" do
        write_tool(tool)

        expect { f.system(tool, *f.public_send(std_args), "--custom") }
          .to output("==> #{tool} --custom\n").to_stdout_from_any_process
      end
    end

    it "shortens setuptools shims in the announcement" do
      write_tool("python3")

      expect { f.system("python3", "-c", "import setuptools, tokenize; exec(open('setup.py').read())") }
        .to output("==> python3 -c import setuptools...\n").to_stdout_from_any_process
    end

    it "prints the command's output as well as logging it when verbose", :aggregate_failures do
      write_tool("make", "echo compiling")

      allow(Context).to receive(:current).and_return(Context::ContextStruct.new(verbose: true))

      expect { f.system("make") }.to output("==> make\ncompiling\n").to_stdout_from_any_process
      expect((f.logs/"01.make.log").read).to end_with("compiling\n")
    end

    it "prints progress dots in place of the command's output when verbose using dots" do
      ENV["HOMEBREW_VERBOSE_USING_DOTS"] = "1"
      write_tool("make", "echo compiling; echo linking")

      allow(Context).to receive(:current).and_return(Context::ContextStruct.new(verbose: true))

      expect { f.system("make") }.to output("==> make\n.\n").to_stdout_from_any_process
    end

    it "raises a build error after logging the configuration when the command fails", :aggregate_failures do
      ENV["HOMEBREW_FAIL_LOG_LINES"] = "3"
      write_tool("make", "echo broken; exit 1")
      allow(SystemConfig).to receive(:dump_verbose_config) { |log| log.puts "HOMEBREW_VERSION: formula_spec" }
      log = f.logs/"01.make.log"

      expect { expect { f.system("make", "install") }.to raise_error(BuildError, "Failed executing: make install") }
        .to output("==> make install\nLast 3 lines from #{log}:\ninstall\n\nbroken\n").to_stdout_from_any_process
      expect(log.read).to include("broken\n", "HOMEBREW_VERSION: formula_spec\n", "PATH: #{tool_dir}:")
    end

    it "filters compiler arguments for Python build scripts", :aggregate_failures do
      write_tool("python")
      refurbished = mktmpdir/"refurbished"
      # The command runs in a forked child, which can only report this through a file.
      allow(ENV).to receive(:refurbish_args) { FileUtils.touch refurbished }

      expect { f.system("python", "setup.py", "build") }.to output.to_stdout_from_any_process

      expect(refurbished).to exist
    end

    it "logs that a command could not be executed", :aggregate_failures do
      allow(SystemConfig).to receive(:dump_verbose_config)

      expect { expect { f.system("no-such-tool") }.to raise_error(BuildError) }
        .to output(/^Failed to execute: no-such-tool$/).to_stdout_from_any_process
    end
  end

  describe "#mktemp" do
    it "runs the block in a temporary directory that is removed afterwards", :aggregate_failures do
      f = formula("foo", url: "foo-1.0")

      temporary_directory = f.mktemp { Pathname.pwd }

      expect(temporary_directory.basename.to_s).to start_with("foo-")
      expect(temporary_directory).not_to exist
    end
  end

  describe "::deprecated_option" do
    it "maps the old option to its replacement for every spec" do
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        head "foo"
        option "with-debug"
        deprecated_option "enable-debug" => "with-debug"
      end

      expect(f.class.specs.map(&:deprecated_options)).to all(eq([DeprecatedOption.new("enable-debug", "with-debug")]))
    end
  end

  describe "::fails_with" do
    it "records the compiler failure for every spec" do
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        head "foo"
        fails_with gcc: "7"
      end
      failures = f.class.specs.map { |spec| spec.compiler_failures.map { |failure| [failure.type, failure.version] } }

      expect(failures).to all(eq([[:gcc, Version.new("7.999")]]))
    end
  end

  describe ".no_autobump!" do
    it "raises an error when used in an unofficial tap" do
      unofficial_tap = Tap.fetch("someone", "repo")
      allow(Tap).to receive(:from_path).and_return(unofficial_tap)

      expect do
        Class.new(Formula) do
          no_autobump! because: "some reason"
        end
      end.to raise_error(ArgumentError, /official Homebrew taps/)
    end

    it "allows usage when tap is official" do
      official_tap = Tap.fetch("Homebrew", "core")
      allow(Tap).to receive(:from_path).and_return(official_tap)

      klass = Class.new(Formula) do
        no_autobump! because: "some reason"
      end
      expect(klass.autobump?).to be(false)
    end
  end
end
