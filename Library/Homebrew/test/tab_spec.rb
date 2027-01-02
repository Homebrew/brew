# typed: true
# frozen_string_literal: true

require "tab"
require "formula"

RSpec.describe Tab do
  sig { returns(Tab) }
  subject(:tab) do
    described_class.new(
      homebrew_version:        HOMEBREW_VERSION,
      used_options:            used_options.as_flags,
      unused_options:          unused_options.as_flags,
      built_as_bottle:         false,
      poured_from_bottle:      true,
      installed_on_request:    true,
      changed_files:           [],
      linkage_files:           ["bin/foo"],
      binary_relocation_files: ["libexec/foo"],
      time:,
      source_modified_time:    0,
      compiler:                "clang",
      stdlib:                  "libcxx",
      runtime_dependencies:    [],
      source:                  {
        "tap"          => CoreTap.instance.to_s,
        "path"         => CoreTap.instance.path.to_s,
        "spec"         => "stable",
        "scm_revision" => "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
        "versions"     => {
          "stable" => "0.10",
          "head"   => "HEAD-1111111",
        },
      },
      arch:                    Hardware::CPU.arch,
      built_on:                DevelopmentTools.build_system_info,
    )
  end

  let(:time) { Time.now.to_i }
  let(:unused_options) { Options.create(%w[--with-baz --without-qux]) }
  let(:used_options) { Options.create(%w[--with-foo --without-bar]) }
  sig { returns(Formula) }
  let(:f) do
    formula(url: "foo-1.0")
  end

  def git_repo = HOMEBREW_CACHE/"tab-spec-git-repo"

  def f_tab_path = f.prefix/"INSTALL_RECEIPT.json"
  def f_tab_content = (TEST_FIXTURE_DIR/"receipt.json").read

  alias_matcher :be_built_with, :be_with

  after do
    FileUtils.rm_rf git_repo
  end

  def git_commit_all
    system "git", "add", "--all"
    system "git", "commit", "-m", "tab spec commit"
  end

  def setup_git_repo(path)
    path.mkpath

    path.cd do
      system "git", "-c", "init.defaultBranch=master", "init"
      FileUtils.touch "README"
      git_commit_all
    end
  end

  specify "defaults" do
    # < 1.1.7 runtime_dependencies were wrong so are ignored
    stub_const("HOMEBREW_VERSION", "1.1.7")

    expect(described_class.empty).to have_attributes(
      homebrew_version:         HOMEBREW_VERSION,
      unused_options:           be_empty,
      used_options:             be_empty,
      changed_files:            nil,
      linkage_files:            nil,
      binary_relocation_files:  nil,
      built_as_bottle:          false,
      poured_from_bottle:       false,
      installed_on_request:     false,
      loaded_from_api:          false,
      loaded_from_internal_api: false,
      stable?:                  true,
      head?:                    false,
      tap:                      nil,
      time:                     nil,
      runtime_dependencies:     nil,
      stable_version:           nil,
      head_version:             nil,
      cxxstdlib:                have_attributes(compiler: DevelopmentTools.default_compiler, type: nil),
      source:                   include("path" => nil),
    )
  end

  test_each(%w[foo qux]) do |option|
    it("was built with #{option}") { expect(tab).to be_built_with(option) }
  end

  test_each(%w[bar baz]) do |option|
    it("was built without #{option}") { expect(tab).not_to be_built_with(option) }
  end

  specify "#without?", :aggregate_failures do
    expect(tab.without?("bar")).to be(true)
    expect(tab.without?("foo")).to be(false)
  end

  specify "#bottle?", :aggregate_failures do
    expect(tab.bottle?).to be(false)
    tab.built_as_bottle = true
    expect(tab.bottle?).to be(true)
  end

  it "records how the formula was installed" do
    expect(tab).to include("with-foo", "without-bar").and have_attributes(
      cxxstdlib:                have_attributes(compiler: :clang, type: :libcxx),
      tap:                      have_attributes(name: "homebrew/core"),
      time:,
      built_as_bottle:          false,
      poured_from_bottle:       true,
      installed_on_request:     true,
      loaded_from_api:          be_falsey,
      loaded_from_internal_api: be_falsey,
    )
  end

  specify "#initialize" do
    # Receipts written by other Homebrew versions carry attributes we no longer know about.
    tab = described_class.new(installed_as_dependency: true, homebrew_version: "1.2.3")
    expect(tab.homebrew_version).to eq("1.2.3")
  end

  specify "#installed_on_request_present?", :aggregate_failures do
    expect(described_class.new).not_to be_installed_on_request_present
    expect(described_class.new(installed_on_request: false)).to be_installed_on_request_present
  end

  describe "#parsed_homebrew_version" do
    it "returns the null version by default" do
      tab = described_class.new
      expect(tab.parsed_homebrew_version).to be Version::NULL
    end

    it "parses a release", :aggregate_failures do
      tab = described_class.new(homebrew_version: "1.2.3")
      expect(tab.parsed_homebrew_version).to eq("1.2.3")
      expect(tab.parsed_homebrew_version).to be < "1.2.3-1-g12789abdf"
      expect(tab.parsed_homebrew_version).to be_a(Version)
    end

    it "compares commit counts after the version changes", :aggregate_failures do
      tab = described_class.new(homebrew_version: "1.2.3")
      tab.homebrew_version = "1.2.4-567-g12789abdf"
      expect(tab.parsed_homebrew_version).to be > "1.2.4"
      expect(tab.parsed_homebrew_version).to be > "1.2.4-566-g21789abdf"
      expect(tab.parsed_homebrew_version).to be < "1.2.4-568-g01789abdf"
    end

    it "compares dirty builds by their commit count", :aggregate_failures do
      tab = described_class.new(homebrew_version: "2.0.0-134-gabcdefabc-dirty")
      expect(tab.parsed_homebrew_version).to be > "2.0.0"
      expect(tab.parsed_homebrew_version).to be > "2.0.0-133-g21789abdf"
      expect(tab.parsed_homebrew_version).to be < "2.0.0-135-g01789abdf"
    end
  end

  describe "#spec" do
    it "returns stable for a receipt spec that is not a spec" do
      tab.source["spec"] = "run_post_install_steps"
      expect(tab.spec).to eq(:stable)
    end
  end

  describe "#runtime_dependencies" do
    let(:tab) { described_class.new }

    it "returns nil for missing dependencies" do
      expect(tab.runtime_dependencies).to be_nil
    end

    it "returns an empty list after recording it on 1.1.6", :aggregate_failures do
      tab.homebrew_version = "1.1.6"
      expect(tab.runtime_dependencies).to be_nil
      tab.runtime_dependencies = []
      expect(tab.runtime_dependencies).to eq([])
    end

    it "ignores dependencies recorded before 1.1.6", :aggregate_failures do
      tab.homebrew_version = "1.1.6"
      tab.runtime_dependencies = []
      expect(tab.runtime_dependencies).not_to be_nil

      tab.homebrew_version = "1.1.5"
      expect(tab.runtime_dependencies).to be_nil
    end

    it "keeps empty dependency lists after 1.1.6", :aggregate_failures do
      tab.runtime_dependencies = []
      tab.homebrew_version = "1.1.7"
      expect(tab.runtime_dependencies).not_to be_nil

      tab.homebrew_version = "1.1.10"
      expect(tab.runtime_dependencies).not_to be_nil
    end

    it "returns recorded dependencies" do
      tab.homebrew_version = "1.1.10"
      tab.runtime_dependencies = [{ "full_name" => "foo", "version" => "1.0" }]
      expect(tab.runtime_dependencies).not_to be_nil
    end
  end

  describe "::runtime_deps_hash" do
    context "with older Homebrew versions" do
      let(:test_tab) { described_class.new }

      before do
        runtime_deps = [Dependency.new("foo")]
        foo = formula("foo", url: "foo-1.0")
        stub_formula_loader foo
        runtime_deps_hash = described_class.runtime_deps_hash(foo, runtime_deps)

        test_tab.homebrew_version = "1.1.6"
        test_tab.runtime_dependencies = runtime_deps_hash
      end

      it "handles older Homebrew versions correctly" do
        expect(test_tab.runtime_dependencies).to eql(
          [{ "full_name" => "foo", "version" => "1.0", "revision" => 0, "pkg_version" => "1.0",
          "declared_directly" => false }],
        )
      end
    end

    context "with declared dependencies" do
      before do
        foo = formula("foo", url: "foo-1.0")
        stub_formula_loader foo
      end

      it "includes declared dependencies" do
        runtime_deps = [Dependency.new("foo")]
        formula = instance_double(Formula, deps: runtime_deps)

        expected_output = [
          {
            "full_name"         => "foo",
            "version"           => "1.0",
            "revision"          => 0,
            "pkg_version"       => "1.0",
            "declared_directly" => true,
          },
        ]
        expect(described_class.runtime_deps_hash(formula, runtime_deps)).to eq(expected_output)
      end
    end

    context "with recursive dependencies" do
      before do
        foo = formula("foo", url: "foo-1.0")
        bar = formula("bar", url: "bar-2.0")
        stub_formula_loader foo
        stub_formula_loader bar
      end

      it "includes recursive dependencies" do
        # Simulating dependencies formula => foo => bar
        formula_declared_deps = [Dependency.new("foo")]
        formula_recursive_deps = [Dependency.new("foo"), Dependency.new("bar")]
        formula = instance_double(Formula, deps: formula_declared_deps)

        expected_output = [
          {
            "full_name"         => "foo",
            "version"           => "1.0",
            "revision"          => 0,
            "pkg_version"       => "1.0",
            "declared_directly" => true,
          },
          {
            "full_name"         => "bar",
            "version"           => "2.0",
            "revision"          => 0,
            "pkg_version"       => "2.0",
            "declared_directly" => false,
          },
        ]
        expect(described_class.runtime_deps_hash(formula, formula_recursive_deps)).to eq(expected_output)
      end
    end

    context "when set" do
      before do
        foo = formula("foo") do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          compatibility_version 1
        end
        stub_formula_loader foo
      end

      it "includes compatibility_version" do
        formula_declared_deps = [Dependency.new("foo")]
        formula_recursive_deps = [Dependency.new("foo")]
        formula = instance_double(Formula, deps: formula_declared_deps)

        expected_output = [
          {
            "full_name"             => "foo",
            "version"               => "1.0",
            "revision"              => 0,
            "pkg_version"           => "1.0",
            "declared_directly"     => true,
            "compatibility_version" => 1,
          },
        ]
        expect(described_class.runtime_deps_hash(formula, formula_recursive_deps)).to eq(expected_output)
      end
    end
  end

  def receipt_attributes
    {
      used_options:             match_array(used_options),
      unused_options:           match_array(unused_options),
      built_as_bottle:          false,
      poured_from_bottle:       true,
      loaded_from_api:          be_falsey,
      loaded_from_internal_api: be_falsey,
      stable?:                  true,
      head?:                    false,
      tap:                      have_attributes(name: "homebrew/core"),
      spec:                     :stable,
      time:                     1_403_827_774,
      cxxstdlib:                have_attributes(compiler: :clang, type: :libcxx),
    }
  end

  test_each([:from_file, :from_file_content]) do |loader|
    describe ":#{loader}" do
      let(:receipt) do
        path = TEST_FIXTURE_DIR/"receipt.json"
        if loader == :from_file
          described_class.from_file(path)
        else
          described_class.from_file_content(path.read, path)
        end
      end

      it "parses a formula receipt" do
        expect(receipt).to have_attributes(
          **receipt_attributes,
          changed_files:        [Pathname("INSTALL_RECEIPT.json"), Pathname("bin/foo")],
          installed_on_request: true,
          runtime_dependencies: [{ "full_name" => "foo", "version" => "1.0" }],
          stable_version:       have_attributes(to_s: "2.14"),
          head_version:         have_attributes(to_s: "HEAD-0000000"),
          source:               include("path" => "/usr/local/Library/Taps/homebrew/homebrew-core/Formula/foo.rb"),
        )
      end
    end
  end

  describe "::from_file" do
    it "returns the same tab for a string and a pathname" do
      path = TEST_FIXTURE_DIR/"receipt.json"

      expect(described_class.from_file(path.to_s)).to be(described_class.from_file(path))
    end
  end

  describe "::from_file_content" do
    it "can parse an old formula Tab file" do
      path = TEST_FIXTURE_DIR/"receipt_old.json"
      expect(described_class.from_file_content(path.read, path)).to have_attributes(
        **receipt_attributes,
        installed_on_request: false,
        runtime_dependencies: nil,
      )
    end

    it "treats a receipt without a spec in a HEAD keg as a HEAD installation" do
      content = (TEST_FIXTURE_DIR/"receipt_old.json").read
      path = HOMEBREW_CELLAR/"foo/HEAD-1234567/INSTALL_RECEIPT.json"

      expect(described_class.from_file_content(content, path).spec).to eq(:head)
    end

    it "raises a parse exception message including the Tab filename" do
      expect { described_class.from_file_content("''", "receipt.json") }.to raise_error(
        JSON::ParserError,
        /receipt.json:/,
      )
    end
  end

  describe "::create" do
    def formula_with_bar_dependency(include_tap: false)
      formula do
        T.bind(self, T.class_of(Formula))
        url "file:///foo-1.0"
        depends_on "bar"
        if include_tap
          depends_on "user/repo/from_tap"
          depends_on "baz" => :build
        end
      end
    end

    context "with a fixed Homebrew version and development tools" do
      before do
        # < 1.1.7 runtime dependencies were wrong so are ignored
        stub_const("HOMEBREW_VERSION", "1.1.7")

        # don't try to load gcc/glibc
        allow(DevelopmentTools).to receive_messages(needs_libc_formula?: false, needs_compiler_formula?: false)

        test_f

        tap = Tap.fetch("user", "repo")
        from_tap = formula("from_tap", path: tap.path/"Formula/from_tap.rb") do
          T.bind(self, T.class_of(Formula))
          url "from_tap-1.0"
          revision 1
        end
        stub_formula_loader from_tap

        stub_formula_loader(formula("bar", url: "bar-2.0"))
        stub_formula_loader(formula("baz", url: "baz-3.0"))
      end

      let(:test_f) { formula_with_bar_dependency(include_tap: true) }

      it "creates a formula Tab", :aggregate_failures do
        tab = described_class.create(test_f, DevelopmentTools.default_compiler, :libcxx)

        runtime_dependencies = [
          { "full_name" => "bar", "version" => "2.0", "revision" => 0, "pkg_version" => "2.0",
            "declared_directly" => true },
          { "full_name" => "user/repo/from_tap", "version" => "1.0", "revision" => 1, "pkg_version" => "1.0_1",
            "declared_directly" => true },
        ]
        expect(tab.runtime_dependencies).to eq(runtime_dependencies)

        expect(tab.source["path"]).to eq(test_f.path.to_s)
        expect(tab.source["scm_revision"]).to be_nil
      end
    end

    context "with a bottle tag for the dependency" do
      subject(:bottle) { bar.bottle_for_tag(tag) }

      before do
        # don't try to load gcc/glibc
        allow(DevelopmentTools).to receive_messages(needs_libc_formula?: false, needs_compiler_formula?: false)

        stub_formula_loader bar

        allow(bar).to receive(:bottle_for_tag).with(tag).and_return(bottle)
      end

      def tag = Utils::Bottles.tag

      let(:bar) do
        bottle_tag = tag.to_sym
        formula("bar", url: "bar-2.0") do
          T.bind(self, T.class_of(Formula))

          bottle do
            rebuild 1
            sha256 bottle_tag => "deadbeef" * 8
          end
        end
      end

      it "records a dependency's bottle rebuild without checking its bottle locations", :aggregate_failures do
        expect(bottle).not_to receive(:compatible_locations?)

        f = formula_with_bar_dependency

        expect(described_class.create(f, DevelopmentTools.default_compiler, :libcxx).runtime_dependencies)
          .to include(hash_including("full_name" => "bar", "bottle_rebuild" => 1))
      end
    end

    it "records a non-default bottle build prefix" do
      f.build = BuildOptions.new(Options.create(["--build-bottle"]), f.options)
      allow(Homebrew).to receive(:default_prefix?).and_return(false)
      stub_const("HOMEBREW_PREFIX", Pathname("/custom/prefix"))

      expect(described_class.create(f, DevelopmentTools.default_compiler, :libcxx).built_prefix)
        .to eq("/custom/prefix")
    end

    it "omits the default bottle build prefix" do
      f.build = BuildOptions.new(Options.create(["--build-bottle"]), f.options)
      allow(Homebrew).to receive(:default_prefix?).and_return(true)

      expect(described_class.create(f, DevelopmentTools.default_compiler, :libcxx).to_bottle_hash)
        .not_to have_key("built_prefix")
    end

    it "can create a formula Tab from an alias" do
      alias_path = CoreTap.instance.alias_dir/"bar"
      f = formula(alias_path:, url: "file:///foo-1.0")
      tab = described_class.create(f, DevelopmentTools.default_compiler, :libcxx)

      expect(tab.source["path"]).to eq(f.alias_path.to_s)
    end

    context "with a VCS formula" do
      subject(:commit) { git_repo.cd { Utils.popen_read("git", "rev-parse", "HEAD").chomp } }

      let(:test_f) do
        repo = git_repo
        formula("tab-spec-git") do
          T.bind(self, T.class_of(Formula))
          url "file://#{repo}", using: :git, branch: "master"
          version "1.0"
        end
      end

      before do
        setup_git_repo(git_repo)

        commit
      end

      it "records the upstream source revision" do
        test_f.active_spec.fetch

        tab = described_class.create(test_f, DevelopmentTools.default_compiler, :libcxx)

        expect(tab.source["scm_revision"]).to eq(commit)
      end
    end
  end

  describe "#other_tap_name" do
    let(:receipt_tap) { Tap.fetch("user/repo") }

    before do
      f.tap = CoreTap.instance
      tab.tap = receipt_tap
    end

    after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"user" }

    it "returns the qualified name when the receipt's tap provides the formula" do
      write_test_file(receipt_tap.new_formula_path(f.name), "")

      expect(tab.other_tap_name(f, f.name)).to eq("user/repo/#{f.name}")
    end

    it "returns nil when the receipt names an invalid tap" do
      write_test_file(receipt_tap.new_formula_path(f.name), "")
      tab.tap = "invalid-tap-name"

      expect(tab.other_tap_name(f, f.name)).to be_nil
    end

    it "returns nil when the receipt's tap is not installed" do
      FileUtils.touch CoreTap.instance.formula_dir/"#{f.name}.rb"

      expect(tab.other_tap_name(f, f.name)).to be_nil
    end

    it "returns nil when the receipt's tap no longer provides the formula" do
      receipt_tap.formula_dir.mkpath

      expect(tab.other_tap_name(f, f.name)).to be_nil
    end

    it "returns the qualified name for a third tap's formula when homebrew/core provides it too" do
      f.tap = Tap.fetch("other/tap")
      FileUtils.touch CoreTap.instance.formula_dir/"#{f.name}.rb"

      expect(tab.other_tap_name(f, f.name)).to eq("user/repo/#{f.name}")
    end

    it "returns the qualified name for a third tap's formula when homebrew/core renamed it" do
      f.tap = Tap.fetch("other/tap")
      allow(CoreTap.instance).to receive(:formula_renames).and_return(f.name => "renamed")
      FileUtils.touch CoreTap.instance.formula_dir/"renamed.rb"

      expect(tab.other_tap_name(f, f.name)).to eq("user/repo/#{f.name}")
    end

    it "does not look in homebrew/core when the receipt's tap provides the formula" do
      f.tap = Tap.fetch("other/tap")
      write_test_file(receipt_tap.new_formula_path(f.name), "")
      expect(CoreTap.instance).not_to receive(:alias_table)
      tab.other_tap_name(f, f.name)
    end

    it "does not look in homebrew/core when that would tap it", :no_api do
      f.tap = Tap.fetch("other/tap")
      allow(CoreTap.instance).to receive(:installed?).and_return(false)
      expect(CoreTap.instance).not_to receive(:alias_table)
      tab.other_tap_name(f, f.name)
    end

    it "returns nil for a third tap's formula when homebrew/core does not provide it" do
      f.tap = Tap.fetch("other/tap")

      expect(tab.other_tap_name(f, f.name)).to be_nil
    end

    it "returns nil when the receipt's tap migrated the formula to the package's tap" do
      write_test_file(receipt_tap.path/"tap_migrations.json", { f.name => "homebrew/core" }.to_json)
      FileUtils.touch CoreTap.instance.formula_dir/"#{f.name}.rb"

      expect(tab.other_tap_name(f, f.name)).to be_nil
    end
  end

  describe "::for_keg" do
    subject(:tab_for_keg) { described_class.for_keg(f.prefix) }

    it "creates a Tab for a given Keg" do
      f.prefix.mkpath
      f_tab_path.write f_tab_content

      expect(tab_for_keg.tabfile).to eq(f_tab_path)
    end

    it "can create a Tab for a non-existent Keg" do
      f.prefix.mkpath

      expect(tab_for_keg.tabfile).to eq(f_tab_path)
    end
  end

  describe "::for_name" do
    it "creates a Tab for a formula without an installed keg" do
      stub_formula_loader f

      expect(described_class.for_name(f.name).source).to include("path" => f.specified_path.to_s)
    end
  end

  describe "::for_formula" do
    it "leaves the tap unknown when the keg has no receipt" do
      f.prefix.mkpath
      expect(described_class.for_formula(f).tap).to be_nil
    end

    it "creates a Tab for a given Formula" do
      tab = described_class.for_formula(f)
      expect(tab.source["path"]).to eq(f.path.to_s)
    end

    it "can create a Tab for a Formula from an alias" do
      alias_path = CoreTap.instance.alias_dir/"bar"
      f = formula(alias_path:, url: "foo-1.0")

      tab = described_class.for_formula(f)
      expect(tab.source["path"]).to eq(alias_path.to_s)
    end

    it "creates a Tab for a given Formula with existing Tab" do
      f.prefix.mkpath
      f_tab_path.write f_tab_content

      tab = described_class.for_formula(f)
      expect(tab.tabfile).to eq(f_tab_path)
    end

    it "uses the opt prefix's Tab without listing installed Kegs" do
      f.prefix.mkpath
      f_tab_path.write f_tab_content
      f.opt_prefix.parent.mkpath
      FileUtils.ln_s f.prefix, f.opt_prefix

      expect(f).not_to receive(:installed_prefixes)
      described_class.for_formula(f)
    end

    it "can create a Tab for a non-existent Formula" do
      f.prefix.mkpath

      tab = described_class.for_formula(f)
      expect(tab.tabfile).to be_nil
    end

    it "can create a Tab for a Formula with multiple Kegs", :aggregate_failures do
      f.prefix.mkpath
      f_tab_path.write f_tab_content

      f2 = formula(url: "foo-2.0")
      f2.prefix.mkpath

      expect(f2.rack).to eq(f.rack)
      expect(f.installed_prefixes.length).to eq(2)

      tab = described_class.for_formula(f)
      expect(tab.tabfile).to eq(f_tab_path)
    end

    it "can create a Tab for a Formula with an outdated Kegs", :aggregate_failures do
      f.prefix.mkpath
      f_tab_path.write f_tab_content

      f2 = formula(url: "foo-2.0")

      expect(f2.rack).to eq(f.rack)
      expect(f.installed_prefixes.length).to eq(1)

      tab = described_class.for_formula(f)
      expect(tab.tabfile).to eq(f_tab_path)
    end
  end

  def bottle_attributes
    {
      homebrew_version:        tab.homebrew_version,
      changed_files:           tab.changed_files,
      linkage_files:           tab.linkage_files,
      binary_relocation_files: tab.binary_relocation_files,
      built_prefix:            tab.built_prefix,
      padded_prefix:           true,
      stdlib:                  tab.stdlib,
      compiler:                tab.compiler,
      runtime_dependencies:    tab.runtime_dependencies,
      arch:                    tab.arch.to_s,
      built_on:                include("os" => tab.built_on&.fetch("os")),
    }
  end

  describe "JSON serialisation" do
    before do
      tab.built_prefix = "/custom/prefix"
      tab.padded_prefix = true
      tab.relocated_build_prefix = "/custom/prefix"
      tab.relocated_files = [Pathname("bin/foo")]
    end

    specify "#to_json" do
      json_tab = described_class.new(**JSON.parse(tab.to_json).transform_keys(&:to_sym))
      expect(json_tab).to have_attributes(
        **bottle_attributes,
        relocated_build_prefix: tab.relocated_build_prefix,
        relocated_files:        tab.relocated_files,
        used_options:           match_array(tab.used_options),
        unused_options:         match_array(tab.unused_options),
        built_as_bottle:        tab.built_as_bottle,
        poured_from_bottle:     tab.poured_from_bottle,
        tap:                    tab.tap,
        spec:                   tab.spec,
        time:                   tab.time,
        stable_version:         tab.stable_version,
        head_version:           tab.head_version,
        source:                 include(tab.source.slice("path", "scm_revision")),
      )
    end
  end

  specify "#to_bottle_hash" do
    tab.built_prefix = "/custom/prefix"
    tab.padded_prefix = true
    tab.relocated_build_prefix = "/custom/prefix"
    json_tab = described_class.new(**JSON.parse(tab.to_bottle_hash.to_json).transform_keys(&:to_sym))
    expect(json_tab).to have_attributes(
      **bottle_attributes,
      relocated_build_prefix: nil,
      source_modified_time:   tab.source_modified_time,
      source:                 include("scm_revision" => tab.source["scm_revision"]),
    )
  end

  describe "#to_s" do
    let(:time_string) { Time.at(1_720_189_863).strftime("%Y-%m-%d at %H:%M:%S") }

    it "returns install information for the Tab" do
      tab = described_class.new(
        poured_from_bottle:       true,
        loaded_from_api:          true,
        loaded_from_internal_api: false,
        time:                     1_720_189_863,
        used_options:             %w[--with-foo --without-bar],
      )
      output = "Poured from bottle using the formulae.brew.sh API on #{time_string} " \
               "with: --with-foo --without-bar"
      expect(tab.to_s).to eq(output)
    end

    it "includes 'Poured from bottle' if the formula was installed from a bottle" do
      tab = described_class.new(poured_from_bottle: true)
      expect(tab.to_s).to include("Poured from bottle")
    end

    it "includes 'Built from source' if the formula was not installed from a bottle" do
      tab = described_class.new(poured_from_bottle: false)
      expect(tab.to_s).to include("Built from source")
    end

    it "includes 'using the formulae.brew.sh API' if the formula was installed from the API" do
      tab = described_class.new(loaded_from_api: true)
      expect(tab.to_s).to include("using the formulae.brew.sh API")
    end

    it "includes 'using the internal formulae.brew.sh API' if the formula was installed from the internal API" do
      tab = described_class.new(loaded_from_api: true, loaded_from_internal_api: true)
      expect(tab.to_s).to include("using the internal formulae.brew.sh API")
    end

    it "does not include 'using the formulae.brew.sh API' if the formula was not installed from the API" do
      tab = described_class.new(loaded_from_api: false)
      expect(tab.to_s).not_to include("using the formulae.brew.sh API")
    end

    it "doesn't include 'using the internal formulae.brew.sh API' if the formula wasn't installed via internal API" do
      tab = described_class.new(loaded_from_api: true, loaded_from_internal_api: false)
      expect(tab.to_s).not_to include("using the internal formulae.brew.sh API")
    end

    it "includes the time value if specified" do
      tab = described_class.new(time: 1_720_189_863)
      expect(tab.to_s).to include("on #{time_string}")
    end

    it "does not include the time value if not specified" do
      tab = described_class.new(time: nil)
      expect(tab.to_s).not_to match(/on %d+-%d+-%d+ at %d+:%d+:%d+/)
    end

    it "includes options if specified" do
      tab = described_class.new(used_options: %w[--with-foo --without-bar])
      expect(tab.to_s).to include("with: --with-foo --without-bar")
    end

    it "not to include options if not specified" do
      tab = described_class.new(used_options: [])
      expect(tab.to_s).not_to include("with: ")
    end
  end

  specify "::remap_deprecated_options" do
    deprecated_options = [DeprecatedOption.new("with-foo", "with-foo-new")]
    remapped_options = described_class.remap_deprecated_options(deprecated_options, tab.used_options)
    expect(remapped_options).to include(Option.new("without-bar"), Option.new("with-foo-new"))
  end
end
