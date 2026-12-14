# typed: true
# frozen_string_literal: true

require "test/support/fixtures/testball"
require "formula"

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

  it "infers the tap from the formula path without looking up a core formula" do
    allow(Formulary).to receive(:core_path).and_raise("unexpected core formula lookup")
    tap = Tap.fetch("user/repo")
    paths = [CoreTap.instance.new_formula_path("testball"), tap.new_formula_path("testball"), fixture("testball.rb")]

    expect(paths.map { |path| Testball.new("testball", path).tap }).to eq([CoreTap.instance, tap, nil])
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
        expect(f.name).to eq(name)
        expect(f.specified_name).to eq(name)
        expect(f.full_name).to eq(full_name)
        expect(f.full_specified_name).to eq(full_name)
        expect(f.path).to eq(path)
        expect(f.alias_path).to be_nil
        expect(f.alias_name).to be_nil
        expect(f.full_alias_name).to be_nil
        expect(f.specified_path).to eq(path)
        expect { klass.new }.to raise_error(ArgumentError)
      end

      specify "formula instantiation with alias", :aggregate_failures do
        expect(f_alias.name).to eq(name)
        expect(f_alias.full_name).to eq(full_name)
        expect(f_alias.path).to eq(path)
        expect(f_alias.alias_path).to eq(CoreTap.instance.alias_dir/alias_name)
        expect(f_alias.alias_name).to eq(alias_name)
        expect(f_alias.specified_name).to eq(alias_name)
        expect(f_alias.specified_path).to eq(Pathname(CoreTap.instance.alias_dir/alias_name))
        full_alias_name = "#{tap.user}/#{tap.repository}/#{alias_name}"
        expect(f_alias.full_alias_name).to eq(full_alias_name)
        expect(f_alias.full_specified_name).to eq(full_alias_name)
        expect { klass.new }.to raise_error(ArgumentError)
      end
    end
  end

  describe "#follow_installed_alias?" do
    let(:f) do
      formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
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
    it "returns the stable executable for a direct Python dependency" do
      f = formula "python-runtime-dependent" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        depends_on "python@3.14"
      end

      expect(f.python3).to eq HOMEBREW_PREFIX/"opt/python@3.14/bin/python3.14"
    end

    it "memoises the executable" do
      f = formula "memoized-python-dependent" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        depends_on "python@3.14"
      end

      expect(f.python3).to equal(f.python3)
    end

    it "clears the memoised executable when the active spec changes" do
      f = formula "python-stable-and-head-dependent" do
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

      f.python3
      f.active_spec = :head

      expect(f.python3).to eq HOMEBREW_PREFIX/"opt/python@3.14/bin/python3.14"
    end

    it "includes build and test dependencies" do
      f = formula "python-build-test-dependent" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        depends_on "python@3.13" => [:build, :test]
      end

      expect(f.python3).to eq HOMEBREW_PREFIX/"opt/python@3.13/bin/python3.13"
    end

    it "de-duplicates the same Python dependency declared with separate tags" do
      f = formula "python-split-tags" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        depends_on "python@3.14" => :build
        depends_on "python@3.14" => :test
      end

      expect(f.python3).to eq HOMEBREW_PREFIX/"opt/python@3.14/bin/python3.14"
    end

    it "fails without a direct versioned Python 3 dependency" do
      f = formula "unversioned-python" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        depends_on "python"
        depends_on "boost-python3"
      end

      expect { f.python3 }
        .to raise_error(RuntimeError,
                        "`unversioned-python` must have exactly one `python@3.x` dependency to use `python3`; " \
                        "found none.")
    end

    it "fails when there are multiple direct Python dependencies" do
      f = formula "multiple-python-dependencies" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        depends_on "python@3.13" => [:build, :test]
        depends_on "python@3.14" => [:build, :test]
      end

      expect { f.python3 }
        .to raise_error(RuntimeError,
                        "`multiple-python-dependencies` must have exactly one `python@3.x` dependency to use " \
                        "`python3`; found python@3.13, python@3.14.")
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
      f_versioned_with_full = formula "foo@2.0" do
        T.bind(self, T.class_of(Formula))
        url "foo-2.0"
      end
      allow(f_versioned_with_full).to receive(:tap).and_return(nil)
      FileUtils.touch f_versioned_with_full.path

      expect(f_versioned_with_full.full_formulae_names).to eq ["foo@2.0-full"]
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
      f = formula "foo@2.0" do
        T.bind(self, T.class_of(Formula))
        url "foo-2.0"
      end
      other_formula = formula "foo" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
      allow(other_formula).to receive_messages(any_version_installed?: true, linked?: true)
      allow(f).to receive(:link_overwrite_formulae).and_return([other_formula])

      expect(f.link_overwrite_reason).to eq("foo is already linked")
    end
  end

  describe "#link_overwrite_formulae" do
    it "deduplicates formulae shared by an alias and canonical name" do
      f = formula "foo@2.0" do
        T.bind(self, T.class_of(Formula))
        url "foo-2.0"
      end
      other_formula = formula "foo@1.0" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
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
      unrelated_formula = formula "bar" do
        T.bind(self, T.class_of(Formula))
        url "bar-1.0"
      end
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
      formula_without_overwrites = formula "qux" do
        T.bind(self, T.class_of(Formula))
        url "qux-1.0"
      end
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

  example "installed alias with core", :aggregate_failures do
    f = formula do
      T.bind(self, T.class_of(Formula))
      url "foo-1.0"
    end

    build_values_with_no_installed_alias = [
      BuildOptions.new(Options.new, f.options),
      Tab.new(source: { "path" => f.path.to_s }),
    ]
    build_values_with_no_installed_alias.each do |build|
      f.build = build
      expect(f.installed_alias_path).to be_nil
      expect(f.installed_alias_name).to be_nil
      expect(f.full_installed_alias_name).to be_nil
      expect(f.full_installed_specified_name).to eq(f.name)
    end

    alias_name = "bar"
    alias_path = CoreTap.instance.alias_dir/alias_name
    CoreTap.instance.alias_dir.mkpath
    FileUtils.ln_sf f.path, alias_path

    f.build = Tab.new(source: { "path" => alias_path.to_s })

    expect(f.installed_alias_path).to eq(alias_path)
    expect(f.installed_alias_name).to eq(alias_name)
    expect(f.full_installed_alias_name).to eq(alias_name)
    expect(f.full_installed_specified_name).to eq(alias_name)
  end

  example "installed alias with tap", :aggregate_failures do
    tap = Tap.fetch("user", "repo")
    name = "foo"
    path = tap.path/"Formula/#{name}.rb"
    f = formula(name, path:) do
      T.bind(self, T.class_of(Formula))
      url "foo-1.0"
    end

    build_values_with_no_installed_alias = [
      BuildOptions.new(Options.new, f.options),
      Tab.new(source: { "path" => f.path.to_s }),
    ]
    build_values_with_no_installed_alias.each do |build|
      f.build = build
      expect(f.installed_alias_path).to be_nil
      expect(f.installed_alias_name).to be_nil
      expect(f.full_installed_alias_name).to be_nil
      expect(f.full_installed_specified_name).to eq(f.full_name)
    end

    alias_name = "bar"
    alias_path = tap.alias_dir/alias_name
    full_alias_name = "#{tap.user}/#{tap.repository}/#{alias_name}"
    tap.alias_dir.mkpath
    FileUtils.ln_sf f.path, alias_path

    f.build = Tab.new(source: { "path" => alias_path.to_s })

    expect(f.installed_alias_path).to eq(alias_path)
    expect(f.installed_alias_name).to eq(alias_name)
    expect(f.full_installed_alias_name).to eq(full_alias_name)
    expect(f.full_installed_specified_name).to eq(full_alias_name)

    FileUtils.rm_rf HOMEBREW_LIBRARY/"Taps/user"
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

  specify "#any_version_installed?", :aggregate_failures do
    f = formula do
      T.bind(self, T.class_of(Formula))
      url "foo"
      version "1.0"
    end

    expect(f).not_to have_any_version_installed

    prefix = HOMEBREW_CELLAR/f.name/"0.1"
    prefix.mkpath
    FileUtils.touch prefix/AbstractTab::FILENAME

    expect(f).to have_any_version_installed
  end

  specify "#formula_opt_bin" do
    f = formula do
      T.bind(self, T.class_of(Formula))
      url "foo"
      version "1.0"
    end

    expect(f.formula_opt_bin("foo")).to eq(HOMEBREW_PREFIX/"opt/foo/bin")
  end

  specify "#migration_needed", :aggregate_failures do
    f = Testball.new("newname")
    f.oldnames = ["oldname"]
    f.tap = CoreTap.instance

    oldname_prefix = (HOMEBREW_CELLAR/"oldname/2.20")
    newname_prefix = (HOMEBREW_CELLAR/"newname/2.10")

    oldname_prefix.mkpath
    oldname_tab = Tab.empty
    oldname_tab.tabfile = oldname_prefix/AbstractTab::FILENAME
    oldname_tab.write

    expect(f).not_to need_migration

    (oldname_prefix/AbstractTab::FILENAME).unlink
    oldname_tab.source["tap"] = "homebrew/core"
    oldname_tab.write

    expect(f).to need_migration

    newname_prefix.mkpath

    expect(f).not_to need_migration
  end

  specify "#oldnames ignores same-name cask-to-formula migrations" do
    tap = Tap.fetch("homebrew", "foo")
    allow(Tap).to receive(:tap_migration_oldnames).with(tap, "same-name-cask")
                                                  .and_return(["same-name-cask"])

    expect(formula("same-name-cask", tap:) do
      T.bind(self, T.class_of(Formula))
      url "https://brew.sh/same-name-cask-1.0.tar.gz"
    end.oldnames).to be_empty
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

    it "returns the latest head prefix" do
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

      prefix = HOMEBREW_CELLAR/f.name/"HEAD-222222_2"

      expect(f.latest_head_prefix).to eq(prefix)
    end
  end

  describe "#latest_head_pkg_version" do
    it "returns the installed version when the head spec is not a VCS" do
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "foo"
        version "2.0"
        head "foo.tar.gz"
      end

      prefix = f.rack/"HEAD"
      prefix.mkpath

      tab = Tab.empty
      tab.tabfile = prefix/AbstractTab::FILENAME
      tab.source["versions"] = { "stable" => "1.0" }
      tab.write

      expect(f.latest_head_pkg_version).to eq(PkgVersion.new(Version.new("HEAD"), 0))
    end

    test_each(%w[1.0 2.0]) do |installed_stable_version|
      it "fetches the new HEAD commit once when the installed stable version is #{installed_stable_version}" do
        repo = mktmpdir
        f = formula "testball" do
          T.bind(self, T.class_of(Formula))
          url "foo"
          version "2.0"
          head "file://#{repo}", using: :git
        end

        git = ->(*args) { Utils.safe_popen_read("git", "-C", repo, *args).chomp }
        git.call("-c", "init.defaultBranch=master", "init", "-q")
        git.call("commit", "-q", "--allow-empty", "-m", "old")
        old_commit = git.call("rev-parse", "--short=7", "HEAD")
        downloader = f.head.downloader
        git.call("clone", "-q", ".", downloader.cached_location.to_s)
        git.call("commit", "-q", "--allow-empty", "-m", "new")
        new_commit = git.call("rev-parse", "--short=7", "HEAD")

        prefix = f.rack/"HEAD-#{old_commit}"
        prefix.mkpath
        tab = Tab.empty
        tab.tabfile = prefix/AbstractTab::FILENAME
        tab.source["versions"] = { "stable" => installed_stable_version }
        tab.write

        aggregate_failures do
          expect(downloader).to receive(:fetch).once.and_call_original
          expect(f.latest_head_pkg_version(fetch_head: true).to_s).to eq("HEAD-#{new_commit}")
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

      f = formula(alias_path:) do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
      f.build = BuildOptions.new(Options.new, f.options)

      expect(f).to have_attributes(alias_path: eq(alias_path), installed_alias_path: be_nil)
    end

    example "alias paths with tab with non alias source path" do
      alias_path = (CoreTap.instance.alias_dir/"another_name")
      source_path = CoreTap.instance.new_formula_path("another_other_name")

      f = formula(alias_path:) do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
      f.build = Tab.new(source: { "path" => source_path.to_s })

      expect(f).to have_attributes(alias_path: eq(alias_path), installed_alias_path: be_nil)
    end

    example "alias paths with tab with alias source path" do
      alias_path = (CoreTap.instance.alias_dir/"another_name")
      source_path = (CoreTap.instance.alias_dir/"another_other_name")

      f = formula(alias_path:) do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
      f.build = Tab.new(source: { "path" => source_path.to_s })
      CoreTap.instance.alias_dir.mkpath
      FileUtils.ln_sf f.path, source_path

      expect(f).to have_attributes(alias_path: eq(alias_path), installed_alias_path: eq(source_path))
    end
  end

  describe "::inreplace" do
    specify "raises build error on failure" do
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/test-1.0.tbz"
      end

      expect { f.inreplace([]) }.to raise_error(BuildError)
    end

    specify "replaces text in file" do
      file = mktmpdir/"test"
      file.binwrite(<<~EOS)
        ab
        bc
        cd
      EOS
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/test-1.0.tbz"
      end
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

    specify "with alias path with a path" do
      alias_path = CoreTap.instance.alias_dir/"alias"
      different_alias_path = CoreTap.instance.alias_dir/"another_alias"

      formula_with_alias = formula "foo" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
      formula_with_alias.build = Tab.empty
      formula_with_alias.build.source["path"] = alias_path.to_s

      formula_without_alias = formula "bar" do
        T.bind(self, T.class_of(Formula))
        url "bar-1.0"
      end
      formula_without_alias.build = Tab.empty
      formula_without_alias.build.source["path"] = formula_without_alias.path.to_s

      formula_with_different_alias = formula "baz" do
        T.bind(self, T.class_of(Formula))
        url "baz-1.0"
      end
      formula_with_different_alias.build = Tab.empty
      formula_with_different_alias.build.source["path"] = different_alias_path.to_s

      formulae = [
        formula_with_alias,
        formula_without_alias,
        formula_with_different_alias,
      ]

      allow(described_class).to receive(:installed).and_return(formulae)

      CoreTap.instance.alias_dir.mkpath
      FileUtils.ln_sf formula_with_alias.path, alias_path

      expect(described_class.installed_with_alias_path(alias_path))
        .to eq([formula_with_alias])
    end
  end

  specify ".url" do
    f = formula do
      T.bind(self, T.class_of(Formula))
      url "foo-1.0"
    end

    expect(f.class.url).to eq("foo-1.0")
  end

  specify ".homepage with a human browser check" do
    f = formula do
      T.bind(self, T.class_of(Formula))
      homepage "https://brew.sh", browsed: "2026-07-26"
      url "https://brew.sh/test-1.0.tar.gz"
    end

    expect(f.homepage_browsed).to eq(Date.new(2026, 7, 26))
  end

  specify ".homepage requires a URL with a human browser check" do
    expect do
      formula do
        T.bind(self, T.class_of(Formula))
        homepage browsed: "2026-07-26"
      end
    end.to raise_error(ArgumentError, "`browsed` requires a homepage URL")
  end

  it "clears the browser check when a formula changes homepage" do
    klass = Class.new(Formula) do
      homepage "https://brew.sh/", browsed: "2026-07-26"
      homepage "https://docs.brew.sh/"
    end

    expect(klass.homepage_browsed).to be_nil
  end

  specify "spec integration", :aggregate_failures do
    f = formula do
      T.bind(self, T.class_of(Formula))
      homepage "https://brew.sh"

      url "https://brew.sh/test-0.1.tbz"
      mirror "https://example.org/test-0.1.tbz"
      sha256 TEST_SHA256

      head "https://brew.sh/test.git", tag: "foo"
    end

    expect(f.homepage).to eq("https://brew.sh")
    expect(f.version).to eq(Version.new("0.1"))
    expect(f).to be_stable
    expect(f.build).to be_a(BuildOptions)
    expect(f.stable.version).to eq(Version.new("0.1"))
    expect(f.head.version).to eq(Version.new("HEAD"))
  end

  specify "#active_spec=", :aggregate_failures do
    f = formula do
      T.bind(self, T.class_of(Formula))
      url "foo"
      version "1.0"
      revision 1
    end

    expect(f.active_spec_sym).to eq(:stable)
    expect(f.active_spec).to eq(f.stable)
    expect(f.pkg_version.to_s).to eq("1.0_1")

    expect { f.active_spec = :head }.to raise_error(FormulaSpecificationError)
    expect { f.active_spec = :name }.to raise_error(FormulaSpecificationError)
  end

  specify "class specs are always initialized" do
    f = formula do
      T.bind(self, T.class_of(Formula))
      url "foo-1.0"
    end

    expect([f.class.stable, f.class.head]).to all(be_a(SoftwareSpec))
  end

  specify "instance specs have different references", :aggregate_failures do
    f = Testball.new
    f2 = Testball.new

    expect(f.stable&.owner).to equal(f)
    expect(f2.stable&.owner).to equal(f2)
  end

  specify "incomplete instance specs are not accessible" do
    f = formula do
      T.bind(self, T.class_of(Formula))
      url "foo-1.0"
    end

    expect(f.head).to be_nil
  end

  describe "#ensure_installed!" do
    let(:f) do
      formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.2.3"
      end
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
  end

  it "honors attributes declared before specs" do
    f = formula do
      T.bind(self, T.class_of(Formula))
      url "foo-1.0"

      depends_on "foo"
    end

    expect([f.class.stable.deps.first.name, f.class.head.deps.first.name]).to all(eq("foo"))
  end

  describe "#pkg_version" do
    specify "simple version" do
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0.bar"
      end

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

  specify "#update_head_version" do
    f = formula do
      T.bind(self, T.class_of(Formula))
      head "foo", using: :git
    end

    cached_location = f.head.downloader.cached_location
    cached_location.mkpath
    cached_location.cd do
      FileUtils.touch "LICENSE"

      system("git", "init")
      system("git", "add", "--all")
      system("git", "commit", "-m", "Initial commit")
    end

    f.update_head_version

    expect(f.head.version).to eq(Version.new("HEAD-5658946"))
  end

  specify "#desc" do
    f = formula do
      T.bind(self, T.class_of(Formula))
      desc "a formula"

      url "foo-1.0"
    end

    expect(f.desc).to eq("a formula")
  end

  specify "#post_install_defined?", :aggregate_failures do
    f1 = formula do
      T.bind(self, T.class_of(Formula))
      url "foo-1.0"

      def post_install
        # do nothing
      end
    end

    f2 = formula do
      T.bind(self, T.class_of(Formula))
      url "foo-1.0"
    end

    expect(f1).to have_post_install_defined
    expect(f2).not_to have_post_install_defined
  end

  specify "#fetch_defined?", :aggregate_failures do
    f1 = formula do
      T.bind(self, T.class_of(Formula))
      url "foo-1.0"

      def fetch
        # do nothing
      end
    end

    f2 = formula do
      T.bind(self, T.class_of(Formula))
      url "foo-1.0"
    end

    expect(f1).to have_fetch_defined
    expect(f2).not_to have_fetch_defined
  end

  specify "#run_post_install prevents build tools from reading user configuration", :aggregate_failures do
    env = {}
    f = formula do
      T.bind(self, T.class_of(Formula))
      url "foo-1.0"
    end

    allow(Tab).to receive(:for_formula).with(f).and_return(f.build)
    allow(f).to receive(:odeprecated)
    allow(f).to receive(:post_install) { env.replace(ENV.to_hash) }
    expect(Dir).to receive(:mktmpdir).with("#{f.name}-postinstall-", HOMEBREW_TEMP).and_call_original

    f.run_post_install

    expect(env).to include(
      "GIT_CONFIG_GLOBAL"     => Utils::Git.no_global_config_file,
      "GIT_TERMINAL_PROMPT"   => "0",
      "GOENV"                 => "off",
      "NPM_CONFIG_USERCONFIG" => File::NULL,
      "PIP_CONFIG_FILE"       => File::NULL,
      "XDG_CONFIG_HOME"       => "#{env.fetch("HOME")}/.config",
    )
  end

  specify "#run_post_install runs install steps before the remaining hook", :aggregate_failures do
    f = formula do
      T.bind(self, T.class_of(Formula))
      url "foo-1.0"
    end

    allow(Tab).to receive(:for_formula).with(f).and_return(f.build)
    allow(f).to receive_messages(post_install_steps_defined?: true, post_install_defined?: true)
    expect(f).to receive(:run_post_install_steps).ordered
    expect(f).to receive(:odeprecated).with("`post_install`", "`post_install_steps`").ordered
    expect(f).to receive(:post_install).ordered

    f.run_post_install
  end

  specify "#post_install_steps", :aggregate_failures do
    f = formula do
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

  specify "#post_install_steps does not default paths to var" do
    f = formula do
      T.bind(self, T.class_of(Formula))
      url "foo-1.0"

      post_install_steps do
        touch "foo/marker"
      end
    end

    expect(f.post_install_steps).to eq([
      { "type" => "touch", "path" => { "path" => "foo/marker" } },
    ])
  end

  specify "#post_install_steps_defined? with an empty block" do
    f = formula do
      T.bind(self, T.class_of(Formula))
      url "foo-1.0"

      # This intentionally declares no steps to test definition tracking.
      # rubocop:disable Lint/EmptyBlock
      post_install_steps do
      end
      # rubocop:enable Lint/EmptyBlock
    end

    expect(f).to have_attributes(post_install_steps: be_empty, post_install_steps_defined?: be(true))
  end

  specify "#post_install_steps can coexist with #post_install" do
    f = formula do
      T.bind(self, T.class_of(Formula))
      url "foo-1.0"

      # This intentionally declares no steps to test definition tracking.
      # rubocop:disable Lint/EmptyBlock
      post_install_steps do
      end
      # rubocop:enable Lint/EmptyBlock

      def post_install; end
    end

    expect([f.post_install_steps_defined?, f.post_install_defined?]).to all(be(true))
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

    it "uses the versioned prefix" do
      f = post_install_steps_formula

      versioned_prefix = f.rack/f.pkg_version.to_s
      FileUtils.rm_f f.opt_prefix
      versioned_prefix.mkpath
      f.opt_prefix.parent.mkpath
      FileUtils.ln_s versioned_prefix, f.opt_prefix

      f.run_post_install_steps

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
    f1 = formula do
      T.bind(self, T.class_of(Formula))
      url "foo-1.0"
    end

    expect(f1.test_fixtures("foo")).to eq(Pathname.new("#{HOMEBREW_LIBRARY_PATH}/test/support/fixtures/foo"))
  end

  specify "#livecheck" do
    f = formula do
      T.bind(self, T.class_of(Formula))
      url "https://brew.sh/test-1.0.tbz"
      livecheck do
        skip "foo"
        url "https://brew.sh/test/releases"
        regex(/test-v?(\d+(?:\.\d+)+)\.t/i)
      end
    end

    expect(f.livecheck).to have_attributes(
      skip?:    be(true),
      skip_msg: "foo",
      url:      "https://brew.sh/test/releases",
      regex:    eq(/test-v?(\d+(?:\.\d+)+)\.t/i),
    )
  end

  describe "#livecheck_defined?" do
    it "returns the configured livecheck from a formula block" do
      klass = Class.new(described_class)
      expect(klass.livecheck { skip "archived" }).to equal(klass.livecheck)
    end

    specify "no `livecheck` block defined" do
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/test-1.0.tbz"
      end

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
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/test-1.0.tbz"
      end

      expect(f.service.to_hash).to eq({})
    end

    specify "service complicated" do
      f = formula do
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
      expect(f.service.to_hash.keys)
        .to contain_exactly(:run, :run_type, :error_log_path, :log_path, :working_dir, :keep_alive)
    end

    specify "service uses simple run" do
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/test-1.0.tbz"
        service do
          T.bind(self, Homebrew::Service)
          run opt_bin/"beanstalkd"
        end
      end

      expect(f.service.to_hash.keys).to contain_exactly(:run, :run_type)
    end

    specify "service with only custom names", :aggregate_failures do
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/test-1.0.tbz"
        service do
          name macos: "custom.macos.beanstalkd", linux: "custom.linux.beanstalkd"
        end
      end

      expect(f.plist_name).to eq("custom.macos.beanstalkd")
      expect(f.plist_names).to eq(["custom.macos.beanstalkd"])
      expect(f.service_name).to eq("custom.linux.beanstalkd")
      expect(f.service_names).to eq(["custom.linux.beanstalkd"])
      expect(f.service.to_hash.keys).to contain_exactly(:name)
    end

    specify "explicit default and compatible macOS service names remain explicit when serialized" do
      canonical_formula = formula "canonical_name" do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/canonical-1.0.tbz"
        service do
          T.bind(self, Homebrew::Service)
          name macos: "sh.brew.canonical_name"
        end
      end
      legacy_formula = formula "legacy_name" do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/legacy-1.0.tbz"
        service do
          T.bind(self, Homebrew::Service)
          name macos: "homebrew.mxcl.legacy_name"
        end
      end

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

    specify "explicit default and compatible systemd service names remain explicit when serialized" do
      legacy_formula = formula "legacy_name" do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/legacy-1.0.tbz"
        service do
          T.bind(self, Homebrew::Service)
          name linux: "homebrew.legacy_name"
        end
      end
      canonical_formula = formula "canonical_name" do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/canonical-1.0.tbz"
        service do
          T.bind(self, Homebrew::Service)
          name linux: "sh.brew.canonical_name"
        end
      end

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

    specify "service with an overridden plist_name" do
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/test-1.0.tbz"

        def plist_name = "custom.override.name"
      end

      expect(f).to have_attributes(
        plist_name:            "custom.override.name",
        plist_names:           eq(["custom.override.name"]),
        launchd_service_paths: eq([HOMEBREW_PREFIX/"opt/formula_name/custom.override.name.plist"]),
      )
    end

    specify "service with an overridden service_name" do
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/test-1.0.tbz"

        def service_name = "custom.override.name"
      end

      expect(f).to have_attributes(
        service_name:          "custom.override.name",
        service_names:         eq(["custom.override.name"]),
        systemd_service_paths: eq([HOMEBREW_PREFIX/"opt/formula_name/custom.override.name.service"]),
      )
    end

    specify "service helpers return data", :aggregate_failures do
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/test-1.0.tbz"
      end

      expect(f.plist_name).to eq("sh.brew.formula_name")
      expect(f.plist_names).to eq(["sh.brew.formula_name", "homebrew.mxcl.formula_name"])
      expect(f.service_name).to eq("sh.brew.formula_name")
      expect(f.service_names).to eq(["sh.brew.formula_name", "homebrew.formula_name"])
      expect(f.launchd_service_path).to eq(HOMEBREW_PREFIX/"opt/formula_name/sh.brew.formula_name.plist")
      expect(f.launchd_service_paths).to eq([
        HOMEBREW_PREFIX/"opt/formula_name/sh.brew.formula_name.plist",
        HOMEBREW_PREFIX/"opt/formula_name/homebrew.mxcl.formula_name.plist",
      ])
      expect(f.systemd_service_path).to eq(HOMEBREW_PREFIX/"opt/formula_name/sh.brew.formula_name.service")
      expect(f.systemd_service_paths).to eq([
        HOMEBREW_PREFIX/"opt/formula_name/sh.brew.formula_name.service",
        HOMEBREW_PREFIX/"opt/formula_name/homebrew.formula_name.service",
      ])
      expect(f.systemd_timer_path).to eq(HOMEBREW_PREFIX/"opt/formula_name/sh.brew.formula_name.timer")
      expect(f.systemd_timer_paths).to eq([
        HOMEBREW_PREFIX/"opt/formula_name/sh.brew.formula_name.timer",
        HOMEBREW_PREFIX/"opt/formula_name/homebrew.formula_name.timer",
      ])
    end
  end

  specify "dependencies", :aggregate_failures do
    # don't try to load/fetch gcc/glibc
    allow(DevelopmentTools).to receive_messages(needs_libc_formula?: false, needs_compiler_formula?: false)

    f1 = formula "f1" do
      T.bind(self, T.class_of(Formula))
      url "f1-1.0"
    end

    f2 = formula "f2" do
      T.bind(self, T.class_of(Formula))
      url "f2-1.0"
    end

    f3 = formula "f3" do
      T.bind(self, T.class_of(Formula))
      url "f3-1.0"

      depends_on "f1" => :build
      depends_on "f2"
    end

    f4 = formula "f4" do
      T.bind(self, T.class_of(Formula))
      url "f4-1.0"

      depends_on "f1"
    end

    stub_formula_loader(f1)
    stub_formula_loader(f2)
    stub_formula_loader(f3)
    stub_formula_loader(f4)

    f5 = formula "f5" do
      T.bind(self, T.class_of(Formula))
      url "f5-1.0"

      depends_on "f3" => :build
      depends_on "f4"
    end

    expect(f5.deps.map(&:name)).to eq(["f3", "f4"])
    expect(f5.recursive_dependencies.map(&:name)).to eq(%w[f1 f2 f3 f4])
    expect(f5.runtime_dependencies.map(&:name)).to eq(["f1", "f4"])
  end

  describe "#runtime_dependencies" do
    specify "runtime dependencies with optional deps from tap", :aggregate_failures do
      tap_loader = double

      # don't try to load/fetch gcc/glibc
      allow(DevelopmentTools).to receive_messages(needs_libc_formula?: false, needs_compiler_formula?: false)

      allow(tap_loader).to receive(:get_formula).and_raise(RuntimeError, "tried resolving tap formula")
      allow(Formulary).to receive(:loader_for).with("foo/bar/f1").and_return(tap_loader)

      f2_path = Tap.fetch("baz", "qux").path/"Formula/f2.rb"
      stub_formula_loader(
        formula("f2", path: f2_path) do
          T.bind(self, T.class_of(Formula))
          url("f2-1.0")
        end,
        "baz/qux/f2",
      )

      f3 = formula "f3" do
        T.bind(self, T.class_of(Formula))
        url "f3-1.0"

        depends_on "foo/bar/f1" => :optional
        depends_on "baz/qux/f2"
      end

      expect(f3.runtime_dependencies.map(&:name)).to eq(["baz/qux/f2"])

      described_class.clear_cache

      f1_path = Tap.fetch("foo", "bar").path/"Formula/f1.rb"
      stub_formula_loader(
        formula("f1", path: f1_path) do
          T.bind(self, T.class_of(Formula))
          url("f1-1.0")
        end,
        "foo/bar/f1",
      )

      f3.build = BuildOptions.new(Options.create(["--with-f1"]), f3.options)

      expect(f3.runtime_dependencies.map(&:name)).to eq(["foo/bar/f1", "baz/qux/f2"])
    end

    it "includes non-declared direct dependencies" do
      formula = Class.new(Testball).new
      dependency = formula("dependency") do
        T.bind(self, T.class_of(Formula))
        url "f-1.0"
      end

      formula.brew { formula.install }
      keg = Keg.for(formula.latest_installed_prefix)
      keg.link

      linkage_checker = instance_double(LinkageChecker, "linkage checker", undeclared_deps: [dependency.name])
      allow(LinkageChecker).to receive(:new).and_return(linkage_checker)

      expect(formula.runtime_dependencies.map(&:name)).to eq [dependency.name]
    end

    it "handles bad tab runtime_dependencies" do
      formula = Class.new(Testball).new

      formula.brew { formula.install }
      tab = Tab.create(formula, DevelopmentTools.default_compiler, :libcxx)
      tab.runtime_dependencies = ["foo"]
      tab.write

      keg = Keg.for(formula.latest_installed_prefix)
      keg.link

      expect(formula.runtime_dependencies.map(&:name)).to be_empty
    end
  end

  describe "#installed_runtime_dependency_names" do
    let(:f) do
      formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
    end

    it "reads the names from the install receipt without their taps" do
      tab = instance_double(Tab, runtime_dependencies: [{ "full_name" => "homebrew/core/bar" }, {}])
      allow(f).to receive(:any_installed_keg).and_return(instance_double(Keg, tab:))

      expect(f.installed_runtime_dependency_names).to eq(["bar"])
    end

    it "falls back to the installed runtime dependencies for receipts without a list" do
      dependency = formula("bar") do
        T.bind(self, T.class_of(Formula))
        url "bar-1.0"
      end
      allow(f).to receive_messages(any_installed_keg: nil, installed_runtime_formula_dependencies: [dependency])

      expect(f.installed_runtime_dependency_names).to eq(["bar"])
    end
  end

  describe "#runtime_installed_formula_dependents" do
    let(:f) do
      formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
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
      other = formula("other") do
        T.bind(self, T.class_of(Formula))
        url "other-1.0"
      end
      dependent = installed_formula("bar", [f.name])
      allow(described_class).to receive(:installed).and_return([dependent])

      expect(dependent).to receive(:installed_runtime_dependency_names).once.and_return([f.name])

      expect(f.runtime_installed_formula_dependents).to eq([dependent])
      expect(other.runtime_installed_formula_dependents).to be_empty
    end
  end

  describe "#missing_dependencies" do
    let(:f) do
      formula("foo") do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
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

    it "does not load untrusted dependencies when the tab has no runtime_dependencies data", :aggregate_failures,
       :trust_store do
      dependency_name = "untrusted/tap/dependency"
      formula = formula("foo") do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        depends_on dependency_name
      end

      allow(formula).to receive(:any_installed_keg).and_return(keg)
      allow(keg).to receive_messages(runtime_dependencies: nil, find: [])
      allow(Homebrew::EnvConfig).to receive(:no_require_tap_trust?).and_return(false)
      allow(Homebrew::Trust).to receive(:trusted?).with(:formula, dependency_name).and_return(false)
      expect(Formulary).not_to receive(:factory).with(dependency_name, any_args)

      expect(formula.missing_dependencies(hide: ["dependency"]).map(&:name)).to eq([dependency_name])
    end

    it "does not expand unqualified dependencies from untrusted taps", :aggregate_failures, :trust_store do
      dependency_name = "dependency"
      formula = formula("foo") do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        depends_on dependency_name
      end
      untrusted_tap = Tap.fetch("untrusted/tap")
      loader = instance_double(Formulary::FormulaLoader, name: dependency_name, tap: untrusted_tap)

      allow(formula).to receive(:any_installed_keg).and_return(keg)
      allow(keg).to receive_messages(runtime_dependencies: nil, find: [])
      allow(Homebrew::EnvConfig).to receive(:no_require_tap_trust?).and_return(false)
      allow(Formulary).to receive(:loader_for).and_call_original
      allow(Formulary).to receive(:loader_for).with(dependency_name, warn: false).and_return(loader)
      allow(Homebrew::Trust).to receive(:trusted?)
        .with(:formula, "#{untrusted_tap}/#{dependency_name}")
        .and_return(false)
      expect(Formulary).not_to receive(:factory).with(dependency_name, any_args)

      expect(formula.missing_dependencies(hide: [dependency_name]).map(&:name)).to eq([dependency_name])
    end

    it "checks canonical names for untrusted aliases and respects hide", :aggregate_failures, :trust_store do
      dependency_name = "untrusted/tap/old"
      formula = formula("foo") do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        depends_on dependency_name
      end
      untrusted_tap = Tap.fetch("untrusted/tap")
      loader = instance_double(Formulary::FormulaLoader, name: "new", tap: untrusted_tap)

      allow(formula).to receive(:any_installed_keg).and_return(keg)
      allow(keg).to receive_messages(runtime_dependencies: nil, find: [])
      allow(Homebrew::EnvConfig).to receive(:no_require_tap_trust?).and_return(false)
      allow(Formulary).to receive(:loader_for).and_call_original
      allow(Formulary).to receive(:loader_for).with(dependency_name, any_args).and_return(loader)
      allow(Homebrew::Trust).to receive(:trusted?)
        .with(:formula, "#{untrusted_tap}/new")
        .and_return(false)
      expect(Formulary).not_to receive(:factory).with(dependency_name, any_args)
      (HOMEBREW_CELLAR/"new").mkpath

      expect(formula.missing_dependencies.map(&:name)).to be_empty
      expect(formula.missing_dependencies(hide: ["old"]).map(&:name)).to eq([dependency_name])
      expect(formula.missing_dependencies(hide: ["new"]).map(&:name)).to eq([dependency_name])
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
      formula("foo") do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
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

  specify "requirements", :aggregate_failures do
    # don't try to load/fetch gcc/glibc
    allow(DevelopmentTools).to receive_messages(needs_libc_formula?: false, needs_compiler_formula?: false)

    f1 = formula "f1" do
      T.bind(self, T.class_of(Formula))
      url "f1-1"

      depends_on xcode: ["1.0", :optional]
    end
    stub_formula_loader(f1)

    xcode = XcodeRequirement.new(["1.0", :optional])

    expect(Set.new(f1.recursive_requirements)).to eq(Set[])

    f1.build = BuildOptions.new(Options.create(["--with-xcode"]), f1.options)

    expect(Set.new(f1.recursive_requirements)).to eq(Set[xcode])

    f1.build = f1.stable.build
    f2 = formula "f2" do
      T.bind(self, T.class_of(Formula))
      url "f2-1"

      depends_on "f1"
    end

    expect(Set.new(f2.recursive_requirements)).to eq(Set[])
    expect(
      f2.recursive_requirements do
        # do nothing
      end.to_set,
    ).to eq(Set[xcode])

    requirements = f2.recursive_requirements do |_dependent, requirement|
      next Dependable::PRUNE if requirement.is_a?(XcodeRequirement)
    end

    expect(Set.new(requirements)).to eq(Set[])
  end

  specify "#to_hash", :aggregate_failures do
    f1 = formula "foo" do
      T.bind(self, T.class_of(Formula))
      url "foo-1.0"

      bottle do
        sha256 cellar: :any, Utils::Bottles.tag.to_sym => TEST_SHA256
      end
    end
    stub_formula_loader(f1)

    h = f1.to_hash

    expect(h).to be_a(Hash)
    expect(h["name"]).to eq("foo")
    expect(h["full_name"]).to eq("foo")
    expect(h["tap"]).to eq("homebrew/core")
    expect(h["versions"]["stable"]).to eq("1.0")
    expect(h["versions"]["bottle"]).to be_truthy
    expect(h["patches"]).to eq([])
  end

  specify "#bottle_hash includes the manifest digest" do
    f = formula "foo" do
      T.bind(self, T.class_of(Formula))
      url "foo-1.0"

      bottle do
        manifest_sha256 TEST_SHA256
        sha256 cellar: :any, Utils::Bottles.tag.to_sym => TEST_SHA256
      end
    end

    expect(f.bottle_hash["manifest_sha256"]).to eq(TEST_SHA256)
  end

  it "includes existing and missing SBOM paths for each installed keg" do
    f = formula("foo") do
      T.bind(self, T.class_of(Formula))
      url "foo-2.0"
    end
    f.prefix("1.0").mkpath
    f.prefix("2.0").mkpath
    (f.prefix("2.0")/"sbom.spdx.json").write("{}")

    expect(f.to_hash["installed"].map { |keg| keg.values_at("version", "sbom") }).to eq([
      ["1.0", nil], ["2.0", (f.prefix("2.0")/"sbom.spdx.json").to_s]
    ])
  end

  specify "#to_hash dependencies" do
    f = formula "foo" do
      T.bind(self, T.class_of(Formula))
      url "foo-1.0"
      depends_on "bar"
      depends_on "baz" => :no_linkage
      head do
        url "foo-HEAD"
        depends_on "qux" => [:test, :no_linkage]
      end
    end
    stub_formula_loader(f)

    expect(f.to_hash).to include(
      "dependencies"            => ["bar", "baz"],
      "test_dependencies"       => [],
      "no_linkage_dependencies" => ["baz"],
      "head_dependencies"       => include("test_dependencies"       => ["qux"],
                                           "no_linkage_dependencies" => ["baz", "qux"]),
    )
  end

  describe "dependency linkage declarations" do
    test_each([[[], [:test, :no_linkage]], [[:no_linkage], [:test]], [[], [:no_linkage]]]
                .flat_map { |tags| [tags, tags.reverse] }) do |(first_tags, second_tags)|
      it "rejects conflicting #{first_tags} then #{second_tags} declarations" do
        expect do
          formula "foo" do
            T.bind(self, T.class_of(Formula))
            url "foo-1.0"
            depends_on "bar" => first_tags
            depends_on "bar" => second_tags
          end
        end.to raise_error(FormulaSpecificationError,
                           'foo: conflicting :no_linkage declarations for "bar" in the stable spec')
      end
    end

    it "allows matching declarations across roles" do
      f = formula "foo" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        depends_on "bar" => :no_linkage
        depends_on "bar" => [:test, :no_linkage]
      end

      expect(f.declared_deps.map(&:tags)).to eq([[:no_linkage], [:test, :no_linkage]])
    end

    it "ignores implicit dependencies when validating declarations" do
      f = formula "foo" do
        T.bind(self, T.class_of(Formula))
        stable do
          url "foo-1.0"
          dependency_collector.add(Dependency.new("bar", [:build, :implicit]))
          depends_on "bar" => :no_linkage
        end
      end

      expect(f.declared_deps.map(&:tags)).to eq([[:build, :implicit], [:no_linkage]])
    end

    it "allows stable and HEAD to have different linkage declarations" do
      f = formula "foo" do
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

      expect([f.stable&.declared_deps&.map(&:tags), f.head&.declared_deps&.map(&:tags)])
        .to eq([[[]], [[:no_linkage]]])
    end

    it "rejects conflicting HEAD declarations while loading stable" do
      expect do
        formula "foo" do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          depends_on "bar"
          head do
            url "foo-HEAD"
            depends_on "bar" => [:test, :no_linkage]
          end
        end
      end.to raise_error(FormulaSpecificationError,
                         'foo: conflicting :no_linkage declarations for "bar" in the head spec')
    end
  end

  describe "#to_hash patches" do
    before do
      allow_any_instance_of(LocalPatch).to receive(:contents).and_return("patch contents")
    end

    it "includes checksums for stable, HEAD and resource patch files" do
      f = formula "foo" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        patch do
          file "Patches/stable.diff"
        end
        resource "bar" do
          url "bar-1.0"
          patch do
            file "Patches/resource.diff"
          end
        end
        head do
          url "https://example.com/foo.git"
          patch do
            file "Patches/head.diff"
          end
          resource "baz" do
            url "baz-1.0"
            patch do
              file "Patches/head-resource.diff"
            end
          end
        end
      end

      expect(f.to_hash["local_patch_checksums"]).to eq(
        %w[stable resource head head-resource].to_h do |name|
          ["Patches/#{name}.diff", Digest::SHA256.hexdigest("patch contents")]
        end,
      )
    end

    shared_examples "an unreadable local patch" do |error|
      let(:f) do
        formula "foo" do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          patch do
            file "Patches/unreadable.diff"
          end
          patch do
            file "Patches/valid.diff"
          end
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

    it "serialises an external patch" do
      f = formula "foo" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        patch do
          url "https://example.com/foo.diff"
          sha256 TEST_SHA256
        end
      end

      expect(f.to_hash["patches"]).to eq([
        { "strip" => "p1", "url" => "https://example.com/foo.diff", "sha256" => TEST_SHA256 },
      ])
    end

    it "serialises an external patch with apply and directory" do
      f = formula "foo" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        patch :p0 do
          url "https://example.com/patches.tar.gz"
          sha256 TEST_SHA256
          directory "src"
          apply "fix-a.patch", "fix-b.patch"
        end
      end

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

    it "serialises an embedded DATA patch" do
      f = formula "foo" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        patch :p1, :DATA
      end

      expect(f.to_hash["patches"]).to eq([{ "strip" => "p1", "data" => true }])
    end

    it "serialises a string patch" do
      f = formula "foo" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        patch :p2, "--- a\n+++ b\n"
      end

      expect(f.to_hash["patches"]).to eq([{ "strip" => "p2", "data" => true }])
    end

    it "serialises type and explicit resolves on an external patch" do
      f = formula "foo" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        patch do
          url "https://example.com/foo.diff"
          sha256 TEST_SHA256
          type :cherry_pick
          resolves "CVE-2024-1111", "CVE-2024-2222"
        end
      end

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

    it "serialises resolves inferred from url and apply paths" do
      f = formula "foo" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        patch do
          url "https://example.com/debian.tar.xz"
          sha256 TEST_SHA256
          apply "patches/CVE-2024-1234.patch", "patches/cve-2024-5678.patch"
        end
      end

      expect(f.to_hash["patches"].first["resolves"]).to eq([
        { "type" => "security", "id" => "CVE-2024-1234" },
        { "type" => "security", "id" => "CVE-2024-5678" },
      ])
    end

    it "serialises non-CVE resolves entries with the appropriate issue type" do
      f = formula "foo" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        patch do
          url "https://example.com/foo.diff"
          sha256 TEST_SHA256
          resolves "CVE-2024-1234", "GHSA-xr7r-f8xq-vfvv", "https://github.com/foo/bar/issues/1"
        end
      end

      expect(f.to_hash["patches"].first["resolves"]).to eq([
        { "type" => "security", "id" => "CVE-2024-1234" },
        { "type" => "security", "id" => "GHSA-xr7r-f8xq-vfvv" },
        { "type" => "defect", "id" => "https://github.com/foo/bar/issues/1" },
      ])
    end

    it "serialises type on a local file patch" do
      f = formula "foo" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        patch do
          file "Patches/foo.diff"
          type :unofficial
        end
      end

      expect(f.to_hash["patches"]).to eq([{ "strip" => "p1", "file" => "Patches/foo.diff", "type" => "unofficial" }])
    end

    it "serialises a local file patch" do
      f = formula "foo" do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        patch do
          file "Patches/foo.diff"
        end
      end

      expect(f.to_hash["patches"]).to eq([{ "strip" => "p1", "file" => "Patches/foo.diff" }])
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

  describe "#eligible_kegs_for_cleanup" do
    def setup_keg(prefix, versions = {})
      prefix.mkpath
      tab = Tab.empty
      tab.tabfile = prefix/AbstractTab::FILENAME
      tab.versions.merge!(versions)
      tab.write
    end

    it "returns Kegs eligible for cleanup", :aggregate_failures do
      f1 = Class.new(Testball) do
        version("1.0")
      end.new

      f2 = Class.new(Testball) do
        version("0.2")
        version_scheme(1)
      end.new

      f3 = Class.new(Testball) do
        version("0.3")
        version_scheme(1)
      end.new

      f4 = Class.new(Testball) do
        version("0.1")
        version_scheme(2)
      end.new

      [f1, f2, f3, f4].each do |f|
        f.brew { f.install }
        Tab.create(f, DevelopmentTools.default_compiler, :libcxx).write
      end

      expect(f1).to be_latest_version_installed
      expect(f2).to be_latest_version_installed
      expect(f3).to be_latest_version_installed
      expect(f4).to be_latest_version_installed
      expect(f3.eligible_kegs_for_cleanup.sort_by(&:version))
        .to eq([f2, f1].map { |f| Keg.new(f.prefix) })
    end

    specify "with pinned Keg", :aggregate_failures do
      f1 = Class.new(Testball) { version("0.1") }.new
      f2 = Class.new(Testball) { version("0.2") }.new
      f3 = Class.new(Testball) { version("0.3") }.new

      f1.brew { f1.install }
      f1.pin
      f2.brew { f2.install }
      f3.brew { f3.install }

      expect(f1.prefix).to eq(Utils::Path.resolved_path(HOMEBREW_PINNED_KEGS/f1.name))
      expect(f1).to be_latest_version_installed
      expect(f2).to be_latest_version_installed
      expect(f3).to be_latest_version_installed
      expect(f3.eligible_kegs_for_cleanup).to eq([Keg.new(f2.prefix)])
    end

    specify "with an older linked Keg" do
      f1 = Class.new(Testball) { version("0.1") }.new
      f2 = Class.new(Testball) { version("0.2") }.new

      f1.brew { f1.install }
      f2.brew { f2.install }
      HOMEBREW_LINKED_KEGS.mkpath
      FileUtils.ln_s f1.prefix, HOMEBREW_LINKED_KEGS/f1.name

      expect(f2.eligible_kegs_for_cleanup(quiet: true)).to be_empty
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

    specify "with HEAD installed" do
      f = formula do
        T.bind(self, T.class_of(Formula))
        version("0.1")
        head("foo")
      end

      ["0.0.1", "0.0.2", "0.1", "HEAD-000000", "HEAD-111111", "HEAD-111111_1"].each do |version|
        prefix = f.prefix(version)
        prefix.mkpath
        tab = Tab.empty
        tab.tabfile = prefix/AbstractTab::FILENAME
        tab.source_modified_time = 1
        tab.write
      end

      eligible_kegs = f.installed_kegs - [Keg.new(f.prefix("HEAD-111111_1")), Keg.new(f.prefix("0.1"))]
      expect(f.eligible_kegs_for_cleanup.sort_by(&:version)).to eq(eligible_kegs.sort_by(&:version))
    end
  end

  describe "#bottle" do
    it "selects a padded bottle using its tab metadata" do
      tag = Utils::Bottles.tag
      f = formula "padded-bottle" do
        T.bind(self, T.class_of(Formula))
        url "padded-bottle-1.0"

        bottle do
          sha256 tag.to_sym => "deadbeef" * 8
        end
      end
      bottle = f.bottle_for_tag(tag)
      stub_const("HOMEBREW_PREFIX", Pathname("/short"))
      stub_const("HOMEBREW_CELLAR", HOMEBREW_PREFIX/"Cellar")
      allow(f).to receive(:bottle_for_tag).with(tag).and_return(bottle)
      allow(bottle).to receive(:compatible_locations?).and_return(true)

      expect([f.bottle, f.bottled?]).to eq([bottle, true])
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
    let(:alias_path) { f.tap.alias_dir/alias_name }

    def alias_name = "bar"

    before do
      stub_formula_loader(f)
      stub_formula_loader(old_formula)
      stub_formula_loader(new_formula)
    end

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

      f2 = formula "foo@2" do
        T.bind(self, T.class_of(Formula))
        url "foo-2.0"
      end

      stub_formula_loader(f2, alias_path)
      expect(f.outdated_kegs).to be_empty
    end

    example "outdated old alias targets installed" do
      f = formula(alias_path:) do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end

      tab = setup_tab_for_prefix(old_alias_target_prefix, path: alias_path)
      old_formula.build = tab
      allow(described_class).to receive(:installed).and_return([old_formula])

      CoreTap.instance.alias_dir.mkpath
      FileUtils.ln_sf f.path, alias_path

      expect(f.outdated_kegs).not_to be_empty
    end

    example "outdated old alias targets not installed" do
      f = formula(alias_path:) do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end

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

    example "outdated mixed taps greater version installed", :aggregate_failures do
      f.tap = CoreTap.instance
      setup_tab_for_prefix(outdated_prefix, tap: "homebrew/core")
      setup_tab_for_prefix(greater_prefix, tap: "user/repo")

      expect(f.outdated_kegs).to be_empty

      setup_tab_for_prefix(greater_prefix, tap: "homebrew/core")
      described_class.clear_cache

      expect(f.outdated_kegs).to be_empty
    end

    example "outdated mixed taps outdated version installed", :aggregate_failures do
      f.tap = CoreTap.instance

      extra_outdated_prefix = HOMEBREW_CELLAR/f.name/"1.0"

      setup_tab_for_prefix(outdated_prefix)
      setup_tab_for_prefix(extra_outdated_prefix, tap: "homebrew/core")
      described_class.clear_cache

      expect(f.outdated_kegs).not_to be_empty

      setup_tab_for_prefix(outdated_prefix, tap: "user/repo")
      described_class.clear_cache

      expect(f.outdated_kegs).not_to be_empty
    end

    example "outdated same version tap installed", :aggregate_failures do
      f.tap = CoreTap.instance
      setup_tab_for_prefix(same_prefix, tap: "homebrew/core")

      expect(f.outdated_kegs).to be_empty

      setup_tab_for_prefix(same_prefix, tap: "user/repo")
      described_class.clear_cache

      expect(f.outdated_kegs).to be_empty
    end

    example "outdated installed head less than stable", :aggregate_failures do
      tab = setup_tab_for_prefix(head_prefix, versions: { "stable" => "1.0" })

      expect(f.outdated_kegs).not_to be_empty

      tab.source["versions"] = { "stable" => f.version.to_s }
      tab.write
      described_class.clear_cache

      expect(f.outdated_kegs).to be_empty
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
      let(:testball_repo) { HOMEBREW_PREFIX/"testball_repo" }

      it "recognises an up-to-date HEAD installation after fetching", :aggregate_failures do
        outdated_stable_prefix = HOMEBREW_CELLAR/"testball/1.0"
        head_prefix_a = HOMEBREW_CELLAR/"testball/HEAD"
        head_prefix_b = HOMEBREW_CELLAR/"testball/HEAD-aaaaaaa_1"
        head_prefix_c = HOMEBREW_CELLAR/"testball/HEAD-18a7103"

        setup_tab_for_prefix(outdated_stable_prefix)
        tab_a = setup_tab_for_prefix(head_prefix_a, versions: { "stable" => "1.0" })
        setup_tab_for_prefix(head_prefix_b)

        testball_repo.mkdir
        testball_repo.cd do
          FileUtils.touch "LICENSE"

          system("git", "-c", "init.defaultBranch=master", "init")
          system("git", "add", "--all")
          system("git", "commit", "-m", "Initial commit")
        end

        expect(f.outdated_kegs(fetch_head: true)).not_to be_empty

        tab_a.source["versions"] = { "stable" => f.version.to_s }
        tab_a.write
        described_class.clear_cache
        expect(f.outdated_kegs(fetch_head: true)).not_to be_empty

        FileUtils.rm_r(head_prefix_a)
        described_class.clear_cache
        expect(f.outdated_kegs(fetch_head: true)).not_to be_empty

        setup_tab_for_prefix(head_prefix_c, source_modified_time: 1)
        described_class.clear_cache
        expect(f.outdated_kegs(fetch_head: true)).to be_empty
      ensure
        FileUtils.rm_r(testball_repo) if testball_repo.exist?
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

      it "checks installed versions against the current version scheme", :aggregate_failures do
        prefix_a = HOMEBREW_CELLAR/"testball/20141009"
        setup_tab_for_prefix(prefix_a, versions: { "stable" => "20141009", "version_scheme" => 1 })

        prefix_b = HOMEBREW_CELLAR/"testball/2.14"
        setup_tab_for_prefix(prefix_b, versions: { "stable" => "2.14", "version_scheme" => 2 })

        expect(f.outdated_kegs).not_to be_empty
        described_class.clear_cache

        prefix_c = HOMEBREW_CELLAR/"testball/20141009"
        setup_tab_for_prefix(prefix_c, versions: { "stable" => "20141009", "version_scheme" => 3 })

        expect(f.outdated_kegs).not_to be_empty
        described_class.clear_cache

        prefix_d = HOMEBREW_CELLAR/"testball/20141011"
        setup_tab_for_prefix(prefix_d, versions: { "stable" => "20141009", "version_scheme" => 3 })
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
    it "preserves an enclosing OS block when entering a software spec" do
      Homebrew::SimulateSystem.with(os: :tahoe) do
        f = formula do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/test-1.0.tar.gz"
          on_macos { stable { depends_on macos: :ventura } }
        end
        expect(f.supports_linux?).to be(true)
      end
    end

    it "detects platform blocks declared inside a software spec for API variations" do
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/test-1.0.tar.gz"
        head do
          url "https://brew.sh/test.git", branch: "main"
          on_macos { depends_on macos: :ventura }
        end
      end
      expect(f.on_system_blocks_exist?).to be(true)
    end

    it "detects platform blocks declared inside a patch for API variations" do
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/test-1.0.tar.gz"
        patch do
          on_linux { file "Patches/linux.diff" }
        end
      end
      expect(f.on_system_blocks_exist?).to be(true)
    end

    it "detects platform blocks declared inside a resource for API variations" do
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/test-1.0.tar.gz"
        resource "foo" do
          on_linux { url "https://brew.sh/foo-1.0.tar.gz" }
        end
      end
      expect(f.on_system_blocks_exist?).to be(true)
    end

    it "requires macOS when an architecture block declares the requirement" do
      Homebrew::SimulateSystem.with(os: :linux, arch: :arm) do
        f = formula do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/test-1.0.tar.gz"
          on_arm { depends_on macos: :ventura }
        end
        expect(f.supports_linux?).to be(false)
      end
    end

    it "keeps later dependencies in the outer OS block after a nested block" do
      Homebrew::SimulateSystem.with(os: :tahoe, arch: :arm) do
        f = formula do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/test-1.0.tar.gz"
          on_macos do
            on_arm { depends_on "foo" }
            depends_on macos: :ventura
          end
        end
        expect(f.supports_linux?).to be(true)
      end
    end

    it "returns false for Linux when macOS is required at the top level" do
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "foo"
        version "1.0"
        depends_on macos: :big_sur
      end

      expect(f.supports_linux?).to be false
    end

    it "returns true for Linux when macOS is required in an on_macos block" do
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "foo"
        version "1.0"
        on_macos do
          depends_on macos: :big_sur
        end
      end

      expect(f.supports_linux?).to be true
    end

    it "returns false for macOS when Linux is required at the top level" do
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "foo"
        version "1.0"
        depends_on :linux
      end

      expect(f).to have_attributes(supports_macos?: be(false), supports_linux?: be(true))
    end

    it "deprecates bare and versioned macOS requirements" do
      expect do
        formula do
          T.bind(self, T.class_of(Formula))
          url "foo"
          version "1.0"
          depends_on :macos
          depends_on macos: :big_sur
        end
      end.to raise_error(MethodDeprecatedError,
                         /`depends_on :macos` with `depends_on macos:` inside an `on_macos` block/)
    end

    it "does not allow duplicate bare macOS requirements" do
      expect do
        formula do
          T.bind(self, T.class_of(Formula))
          url "foo"
          version "1.0"
          depends_on :macos
          depends_on :macos
        end
      end.to raise_error(ArgumentError, "`depends_on :macos` cannot be combined with another macOS `depends_on`")
    end

    it "does not allow duplicate top-level Linux requirements" do
      expect do
        Class.new(Formula) do
          depends_on :linux
          depends_on :linux
        end
      end.to raise_error(ArgumentError, /Only a single 'depends_on linux' is allowed/)
    end

    it "returns false for Linux when maximum macOS is required at the top level" do
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "foo"
        version "1.0"
        depends_on maximum_macos: :tahoe
      end

      expect(f.supports_linux?).to be false
    end

    it "does not allow Linux then macOS requirements" do
      expect do
        formula do
          T.bind(self, T.class_of(Formula))
          url "foo"
          version "1.0"
          depends_on :linux
          depends_on macos: :big_sur
        end
      end.to raise_error(ArgumentError, "`depends_on :linux` cannot be combined with `depends_on macos:`")
    end

    it "does not allow macOS then Linux requirements" do
      expect do
        formula do
          T.bind(self, T.class_of(Formula))
          url "foo"
          version "1.0"
          depends_on macos: :big_sur
          depends_on :linux
        end
      end.to raise_error(ArgumentError, "`depends_on :linux` cannot be combined with `depends_on macos:`")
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
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end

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
      formula_path = tap.formula_dir/"untrusted.rb"
      formula_path.dirname.mkpath
      formula_path.write <<~RUBY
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
  end

  describe "#std_cabal_v2_args" do
    let(:f) do
      formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
    end

    it "allows changing the installation directory" do
      expect(f.std_cabal_v2_args(installdir: "/tmp/foo")).to include("--installdir=/tmp/foo")
    end

    it "excludes installation arguments when `installdir: false`" do
      expect(f.std_cabal_v2_args(installdir: false)).not_to include(a_string_starting_with("--install"))
    end

    context "when running on Linux", :needs_linux do
      it "includes flag for PIE on arm" do
        allow(Hardware::CPU).to receive(:arm?).and_return(true)
        expect(f.std_cabal_v2_args).to include("--ghc-option=-pie")
      end

      it "excludes flag for PIE on non-arm" do
        allow(Hardware::CPU).to receive(:arm?).and_return(false)
        expect(f.std_cabal_v2_args).not_to include("--ghc-option=-pie")
      end
    end
  end

  describe "#std_cargo_fetch_args" do
    it "returns the standard dependency fetch arguments" do
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
      expect(f.std_cargo_fetch_args).to eq(["--locked", "--target", "host-tuple"])
    end
  end

  describe "#std_cargo_args" do
    before { allow(ENV).to receive(:make_jobs).and_return(10) }

    it "excludes `--offline` by default" do
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
      expect(f.std_cargo_args).not_to include("--offline")
    end

    it "includes `--offline` when formula has fetch phase" do
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        def fetch; end
      end
      expect(f.std_cargo_args).to include("--offline")
    end
  end

  shared_context "with a Go formula" do
    let(:f) do
      formula do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/foo-1.0.tar.gz"
      end
    end
  end

  describe "#std_go_args" do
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
  end

  describe "#std_go_args with `ldflags: :goreleaser`" do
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
      formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
    end

    it "filters packages uploaded within the last day" do
      expect(f.std_pip_args).to include("--uploaded-prior-to=P1D")
    end
  end

  describe "#std_shards_args" do
    subject(:args) { f.std_shards_args }

    let(:f) do
      formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
    end

    it "sets expected defaults" do
      expect(args).to contain_exactly("--production", "--release", "--no-debug")
    end

    it "allows enabling debug symbols" do
      allow(ENV).to receive(:debug_symbols?).and_return(true)
      expect(args).to contain_exactly("--production", "--release", "--debug")
    end
  end

  describe "#std_swift_args" do
    let(:f) do
      formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
    end

    it "allows controlling parallel jobs" do
      allow(ENV).to receive(:make_jobs).and_return(5)
      expect(f.std_swift_args.join(" ")).to include("--jobs 5")
    end

    it "disables non-writable sandbox path on macOS", :needs_macos do
      expect(f.std_swift_args).to include("--disable-sandbox")
    end

    it "includes override for ld shim on Linux", :needs_linux do
      expect(f.std_swift_args).to include("-use-ld=ld")
    end
  end

  describe "#std_zig_args" do
    let(:f) do
      formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
    end

    it "raises an error when provided an unknown release mode" do
      expect { f.std_zig_args(release_mode: :test) }.to raise_error(ArgumentError)
    end

    it "includes equivalent Zig CPU for known target arch" do
      allow(ENV).to receive(:effective_arch).and_return(:arm_vortex_tempest)
      expect(f.std_zig_args).to include("-Dcpu=apple_m1")
    end

    it "allows overriding Zig CPU" do
      expect(f.std_zig_args(cpu: :generic)).to include("-Dcpu=generic")
    end
  end

  describe "#common_sandbox_env" do
    let(:f) do
      formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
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
