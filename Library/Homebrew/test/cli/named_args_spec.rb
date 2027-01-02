# typed: true
# frozen_string_literal: true

require "cli/named_args"

RSpec.describe Homebrew::CLI::NamedArgs do
  let(:foo) do
    formula "foo" do
      T.bind(self, T.class_of(Formula))
      url "https://brew.sh"
      version "1.0"
    end
  end
  let(:bar) do
    formula "bar" do
      T.bind(self, T.class_of(Formula))
      url "https://brew.sh"
      version "1.0"
    end
  end
  let(:baz) do
    Cask::CaskLoader::FromContentLoader.new(+<<~RUBY, tap: CoreCaskTap.instance).load(config: nil)
      cask "baz" do
        version "1.0"
      end
    RUBY
  end

  def setup_unredable_formula(name)
    error = FormulaUnreadableError.new(name, RuntimeError.new("testing"))
    allow(Formulary).to receive(:factory).with(name, any_args).and_raise(error)
  end

  def setup_unredable_cask(name)
    error = Cask::CaskUnreadableError.new(name, "testing")
    allow(Cask::CaskLoader).to receive(:load).with(name, any_args).and_raise(error)

    config = instance_double(Cask::Config)
    allow(Cask::Config).to receive(:from_args).and_return(config)
  end

  describe "#to_formulae" do
    it "returns formulae" do
      stub_formula_loader foo, call_original: true
      stub_formula_loader bar

      expect(described_class.new("foo", "bar").to_formulae).to eq [foo, bar]
    end

    it "raises an error when a Formula is unavailable" do
      expect { described_class.new("mxcl").to_formulae }.to raise_error FormulaUnavailableError
    end

    it "returns an empty array when there are no Formulae" do
      expect(described_class.new.to_formulae).to be_empty
    end
  end

  describe "#to_formulae_and_casks" do
    subject(:foo_cask) do
      Cask::CaskLoader::FromContentLoader.new(+<<~RUBY, tap: CoreCaskTap.instance).load(config: nil)
        cask "foo" do
          version "1.0"
        end
      RUBY
    end

    shared_context "when only installed cask metadata remains" do
      let(:installed_caskfile) do
        Cask::Caskroom.path/"removed-cask/.metadata/1.0/20250101000000.000/Casks/removed-cask.rb"
      end

      before do
        installed_caskfile.dirname.mkpath
        installed_caskfile.write 'cask "removed-cask" do version "1.0" end'
      end
    end

    context "when only installed cask metadata remains", :no_api do
      include_context "when only installed cask metadata remains"

      test_each([:latest_kegs, :default_kegs, :kegs, :resolve, :resolve_cask]) do |method|
        it "resolves installed casks with #{method}" do
          expect(described_class.new("removed-cask").to_formulae_and_casks(only: :cask, method:).first)
            .to have_attributes(token: "removed-cask", sourcefile_path: installed_caskfile)
        end
      end

      it "keeps ordinary name lookup independent of installed metadata" do
        expect { described_class.new("removed-cask").to_casks }.to raise_error(Cask::CaskUnavailableError)
      end
    end

    context "when only installed cask metadata remains with installed Ruby", :no_api do
      include_context "when only installed cask metadata remains"

      before do
        ENV["HOMEBREW_REQUIRE_TAP_TRUST"] = "1"
        installed_caskfile.write 'raise "untrusted metadata evaluated"'
        receipt = Cask::Caskroom.path/"removed-cask/.metadata"/AbstractTab::FILENAME
        receipt.write({ source: { tap: "user/removed" } }.to_json)
      end

      it "checks the receipt's tap before evaluation", :trust_store do
        expect do
          described_class.new("user/removed/removed-cask").to_formulae_and_casks(only: :cask, method: :resolve_cask)
        end.to raise_error(Homebrew::UntrustedTapError)
      end
    end

    context "without loading missing artifacts from its tap" do
      let(:test_tap) { Tap.fetch("thirdparty", "untrusted") }

      let(:installed_caskfile) do
        Cask::Caskroom.path/"test-cask/.metadata/1.0/20250101000000.000/Casks/test-cask.json"
      end

      before do
        write_test_file(test_tap.cask_dir/"test-cask.rb", 'raise "untrusted cask evaluated"')

        installed_caskfile.dirname.mkpath
        installed_caskfile.write("{}")
        receipt = Cask::Caskroom.path/"test-cask/.metadata"/AbstractTab::FILENAME
        receipt.write({ source: { tap: test_tap.name } }.to_json)
      end

      after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"thirdparty" }

      it "resolves untrusted installed JSON", :trust_store do
        expect(described_class.new("thirdparty/untrusted/test-cask").to_formulae_and_casks(only:   :cask,
                                                                                           method: :kegs))
          .to contain_exactly(have_attributes(token: "test-cask", tap: test_tap, sourcefile_path: installed_caskfile))
      end
    end

    it "returns formulae and casks" do
      stub_formula_loader foo, call_original: true
      stub_cask_loader baz, call_original: true

      expect(described_class.new("foo", "baz").to_formulae_and_casks).to eq [foo, baz]
    end

    context "when resolving a qualified formula" do
      let(:test_tap) { Tap.fetch("thirdparty", "packages") }

      let(:package_name) { "#{test_tap.name}/testball" }

      before do
        test_tap.formula_dir.mkpath
        FileUtils.cp TEST_FIXTURE_DIR/"testball.rb", test_tap.formula_dir
        test_tap.cask_dir.mkpath
        FileUtils.touch test_tap.cask_dir/"testball.rb"
        Homebrew::Trust.trust!(:formula, package_name)
      end

      after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"thirdparty" }

      it "reports a matching cask without loading it", :aggregate_failures,
         :trust_store do
        expect(Cask::CaskLoader).not_to receive(:load)

        expect { expect(described_class.new(package_name).to_formulae_and_casks).to contain_exactly(be_a(Formula)) }
          .to output(/Treating .* as a formula.*--cask/).to_stderr
      end
    end

    context "when both formula and cask are present" do
      before do
        stub_formula_loader foo
        stub_cask_loader foo_cask
      end

      it "returns formula by default" do
        expect(described_class.new("foo").to_formulae_and_casks).to eq [foo]
      end

      it "returns formula if loading formula only" do
        expect(described_class.new("foo").to_formulae_and_casks(only: :formula)).to eq [foo]
      end

      it "returns cask if loading cask only" do
        expect(described_class.new("foo").to_formulae_and_casks(only: :cask)).to eq [foo_cask]
      end
    end

    context "when a non-core formula and a core cask are present" do
      let(:non_core_formula) do
        formula "foo", tap: Tap.fetch("some/tap") do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh"
          version "1.0"
        end
      end

      before do
        stub_formula_loader non_core_formula, "foo"
        stub_cask_loader foo_cask
      end

      it "returns the cask by default" do
        expect(described_class.new("foo").to_formulae_and_casks).to eq [foo_cask]
      end

      it "returns formula if loading formula only" do
        expect(described_class.new("foo").to_formulae_and_casks(only: :formula)).to eq [non_core_formula]
      end

      it "returns cask if loading cask only" do
        expect(described_class.new("foo").to_formulae_and_casks(only: :cask)).to eq [foo_cask]
      end
    end

    context "when a non-core formula is present" do
      let(:non_core_formula) { formula "foo", tap: Tap.fetch("some/tap"), url: "https://brew.sh/foo-1.0.tar.gz" }

      before { stub_formula_loader non_core_formula, "foo" }

      it "returns the formula and says how to load a cask from another tap", :aggregate_failures do
        stub_cask_loader Cask::Cask.new("foo", tap: Tap.fetch("other/tap"))

        expect { expect(described_class.new("foo").to_formulae_and_casks).to eq [non_core_formula] }
          .to output(%r{Treating foo as a formula\. For the cask, use other/tap/foo or specify the `--cask` flag\.})
          .to_stderr
      end

      it "returns the formula and reports an unreadable cask", :aggregate_failures do
        setup_unredable_cask "foo"

        expect { expect(described_class.new("foo").to_formulae_and_casks).to eq [non_core_formula] }
          .to output(/Failed to load cask: foo\n.*testing.*Treating foo as a formula\.$/m).to_stderr
      end
    end

    context "when both formula and cask are unreadable" do
      before do
        setup_unredable_formula "foo"
        setup_unredable_cask "foo"
      end

      it "raises an error" do
        expect { described_class.new("foo").to_formulae_and_casks }.to raise_error(FormulaUnreadableError)
      end

      it "raises an error if loading formula only" do
        expect { described_class.new("foo").to_formulae_and_casks(only: :formula) }
          .to raise_error(FormulaUnreadableError)
      end

      it "raises an error if loading cask only" do
        expect { described_class.new("foo").to_formulae_and_casks(only: :cask) }
          .to raise_error(Cask::CaskUnreadableError)
      end
    end

    it "raises an error when neither formula nor cask is present" do
      expect do
        described_class.new("foo").to_formulae_and_casks
      end.to raise_error(FormulaOrCaskUnavailableError)
    end

    it "names the tap when neither formula nor cask is present in it" do
      expect { described_class.new("some/tap/foo").to_formulae_and_casks }
        .to raise_error(an_instance_of(TapFormulaOrCaskUnavailableError)
          .and(having_attributes(tap: Tap.fetch("some/tap"), name: "some/tap/foo")))
    end

    it "raises an error for an unknown loading method" do
      expect { described_class.new("foo").to_formulae_and_casks(method: :unknown) }
        .to raise_error(RuntimeError)
    end

    it "returns formula when formula is present and cask is unreadable", :aggregate_failures do
      stub_formula_loader foo
      setup_unredable_cask "foo"

      expect(described_class.new("foo").to_formulae_and_casks).to eq [foo]
      expect { described_class.new("foo").to_formulae_and_casks }.to output(/Failed to load cask: foo/).to_stderr
    end

    it "returns cask when formula is unreadable and cask is present", :aggregate_failures do
      setup_unredable_formula "foo"
      stub_cask_loader foo_cask

      expect(described_class.new("foo").to_formulae_and_casks).to eq [foo_cask]
      expect { described_class.new("foo").to_formulae_and_casks }.to output(/Failed to load formula: foo/).to_stderr
    end

    it "raises an error when formula is absent and cask is unreadable" do
      setup_unredable_cask "foo"

      expect { described_class.new("foo").to_formulae_and_casks }.to raise_error(Cask::CaskUnreadableError)
    end

    it "raises an error when formula is unreadable and cask is absent" do
      setup_unredable_formula "foo"

      expect { described_class.new("foo").to_formulae_and_casks }.to raise_error(FormulaUnreadableError)
    end

    it "warns about a tapped cask of the same name in a new process", :cask, :integration_test, :no_api do
      setup_test_formula "local-caffeine", <<~RUBY
        homepage "https://brew.sh/local-caffeine"
        url "https://brew.sh/local-caffeine-1.0"
      RUBY
      warning = <<~EOS
        Warning: Treating local-caffeine as a formula. For the cask, use homebrew/cask/local-caffeine or specify the `--cask` flag. To silence this message, use the `--formula` flag.
      EOS

      expect { brew "home", "local-caffeine", "HOMEBREW_BROWSER" => "echo" }
        .to output("Opening homepage for Formula local-caffeine\nhttps://brew.sh/local-caffeine\n").to_stdout
        .and output(warning).to_stderr
        .and be_a_success
    end
  end

  describe "#to_resolved_formulae" do
    it "returns resolved formulae" do
      allow(Formulary).to receive(:resolve).and_return(foo, bar)

      expect(described_class.new("foo", "bar").to_resolved_formulae).to eq [foo, bar]
    end
  end

  describe "#to_formulae_and_casks_with_taps" do
    it "fails for formulae and casks that are not in installed taps" do
      untapped_formula = formula "foo", tap: Tap.fetch("some/tap"), url: "https://brew.sh/foo-1.0.tar.gz"
      stub_formula_loader untapped_formula, "foo", call_original: true
      stub_cask_loader baz, call_original: true
      message = <<~EOS
        These formulae and casks are not in any locally installed taps!

          baz
          foo

        You may need to run `brew tap` to install additional taps.
      EOS

      expect { described_class.new("foo", "baz").to_formulae_and_casks_with_taps }
        .to raise_error(SystemExit).and output(/#{Regexp.escape(message)}/).to_stderr
    end
  end

  describe "#to_resolved_casks" do
    it "returns casks loaded in preference from their installed caskfiles" do
      allow(Cask::CaskLoader).to receive(:load_prefer_installed).and_return(baz)

      expect(described_class.new("baz").to_resolved_casks).to eq [baz]
    end
  end

  describe "#to_resolved_formulae_to_casks" do
    it "returns resolved formulae, as well as casks" do
      allow(Formulary).to receive(:resolve).and_call_original
      allow(Formulary).to receive(:resolve).with("foo", any_args).and_return foo
      stub_cask_loader baz, call_original: true

      resolved_formulae, casks = described_class.new("foo", "baz").to_resolved_formulae_to_casks

      expect([resolved_formulae, casks]).to eq([[foo], [baz]])
    end
  end

  describe "#to_casks" do
    it "returns casks" do
      stub_cask_loader baz

      expect(described_class.new("baz").to_casks).to eq [baz]
    end
  end

  describe "#to_kegs" do
    before do
      (HOMEBREW_CELLAR/"foo/1.0").mkpath
      (HOMEBREW_CELLAR/"foo/2.0").mkpath
      (HOMEBREW_CELLAR/"bar/1.0").mkpath
    end

    it "resolves kegs with #resolve_kegs" do
      expect(described_class.new("foo", "bar").to_kegs.map(&:name)).to eq ["foo", "foo", "bar"]
    end

    test_each([[["foo"], ["1.0", "2.0"]], [[], []]]) do |args, versions|
      it "returns the installed keg versions for #{args.inspect}" do
        expect(described_class.new(*args).to_kegs.map { |k| k.version.version.to_s }.sort).to eq(versions)
      end
    end

    it "raises an error when a Keg is unavailable" do
      expect { described_class.new("baz").to_kegs }.to raise_error NoSuchKegError
    end

    it "suggests uninstalling an installed cask of the same name when a Keg is unavailable" do
      allow(Cask::Caskroom).to receive(:casks).and_return([baz])

      expect { described_class.new("baz").to_kegs }
        .to raise_error(NoSuchKegError).and output(<<~EOS).to_stderr
          Found a cask named "baz" instead. Try
            brew uninstall --cask baz

        EOS
    end

    context "when a keg specifies a tap" do
      let(:tab) { instance_double(Tab, tap: Tap.fetch("user", "repo")) }

      before do
        allow_any_instance_of(Keg).to receive(:tab).and_return(tab)
      end

      it "returns kegs if no tap is specified" do
        stub_formula_loader bar, "user/repo/bar"

        expect(described_class.new("bar").to_kegs.map(&:name)).to eq ["bar"]
      end

      it "returns kegs if the tap is specified" do
        stub_formula_loader bar, "user/repo/bar"

        expect(described_class.new("user/repo/bar").to_kegs.map(&:name)).to eq ["bar"]
      end

      it "raises an error if there is no tap match" do
        stub_formula_loader bar, "other/tap/bar"

        expect do
          described_class.new("other/tap/bar").to_kegs
        end.to raise_error(NoSuchKegError, %r{from tap other/tap})
      end
    end
  end

  describe "#to_default_kegs" do
    before do
      (HOMEBREW_CELLAR/"foo/1.0").mkpath
      (HOMEBREW_CELLAR/"bar/1.0").mkpath
      linked_path = (HOMEBREW_CELLAR/"foo/2.0")
      linked_path.mkpath
      Keg.new(linked_path).link
    end

    it "resolves kegs with #resolve_default_keg" do
      expect(described_class.new("foo", "bar").to_default_kegs.map(&:name)).to eq ["foo", "bar"]
    end

    it "lists the installed versions if there is no formula to choose a default" do
      (HOMEBREW_CELLAR/"bar/2.0").mkpath

      expect { described_class.new("bar").to_default_kegs }.to raise_error(MultipleVersionsInstalledError, <<~EOS)
        bar has multiple installed versions: 1.0, 2.0
        Run `brew uninstall --force bar` to remove all versions.
      EOS
    end

    it "resolves the default keg" do
      expect(described_class.new("foo").to_default_kegs.map { |k| k.version.version.to_s }).to eq ["2.0"]
    end

    context "with kegs from different taps" do
      before do
        stub_formula_loader foo, "user/repo/foo"
        %w[0.9 1.0].each do |version|
          write_test_file(foo.rack/version/AbstractTab::FILENAME, { source: { tap: "user/repo" } }.to_json)
        end
        (foo.rack/"2.0"/AbstractTab::FILENAME).write({ source: { tap: "other/tap" } }.to_json)
      end

      it "ignores an opt link to another tap's keg" do
        expect(described_class.new("user/repo/foo").to_default_kegs).to eq [Keg.new(HOMEBREW_CELLAR/"foo/1.0")]
      end

      it "ignores a linked keg from another tap" do
        (HOMEBREW_PREFIX/"opt/foo").unlink

        expect(described_class.new("user/repo/foo").to_default_kegs).to eq [Keg.new(HOMEBREW_CELLAR/"foo/1.0")]
      end

      it "refuses to choose another tap's latest prefix when several kegs match" do
        (HOMEBREW_PREFIX/"opt/foo").unlink
        Keg.new(HOMEBREW_CELLAR/"foo/2.0").unlink
        allow(foo).to receive(:latest_installed_prefix).and_return(HOMEBREW_CELLAR/"foo/2.0")

        expect { described_class.new("user/repo/foo").to_default_kegs }
          .to raise_error(MultipleVersionsInstalledError, %r{--force user/repo/foo})
      end
    end

    it "when there are no matching kegs returns an empty array" do
      expect(described_class.new.to_default_kegs).to be_empty
    end
  end

  describe "#to_latest_kegs" do
    before do
      (HOMEBREW_CELLAR/"foo/1.0").mkpath
      (HOMEBREW_CELLAR/"foo/2.0").mkpath
      (HOMEBREW_CELLAR/"bar/1.0").mkpath
      (HOMEBREW_CELLAR/"baz/HEAD-1").mkpath
      head2 = HOMEBREW_CELLAR/"baz/HEAD-2"
      head2.mkpath
      (head2/"INSTALL_RECEIPT.json").write (TEST_FIXTURE_DIR/"receipt.json").read
    end

    it "resolves the latest kegs with #resolve_latest_keg" do
      latest_kegs = described_class.new("foo", "bar", "baz").to_latest_kegs
      expect([latest_kegs.map(&:name), latest_kegs.map { |k| k.version.version.to_s }])
        .to eq([["foo", "bar", "baz"], ["2.0", "1.0", "HEAD-2"]])
    end

    it "when there are no matching kegs returns an empty array" do
      expect(described_class.new.to_latest_kegs).to be_empty
    end
  end

  describe "#to_kegs_to_casks" do
    before do
      (HOMEBREW_CELLAR/"foo/1.0").mkpath
    end

    it "reports the missing keg when a formula name is an uninstalled cask's old token", :cask, :no_api do
      (HOMEBREW_CELLAR/"foo/1.0").rmdir
      stub_formula_loader foo
      allow(CoreCaskTap.instance).to receive(:cask_renames).and_return("foo" => "local-caffeine")

      expect { described_class.new("foo").to_kegs_to_casks }
        .to raise_error(NoSuchKegError, "No such keg: #{HOMEBREW_CELLAR}/foo")
    end

    it "reports the missing keg of a formula that is not installed" do
      (HOMEBREW_CELLAR/"foo/1.0").rmdir
      stub_formula_loader foo

      expect { described_class.new("foo").to_kegs_to_casks }.to raise_error(NoSuchKegError, /No such keg: .*foo/)
    end

    it "returns kegs, as well as casks" do
      stub_cask_loader baz, call_original: true

      kegs, casks = described_class.new("foo", "baz").to_kegs_to_casks

      expect([kegs.map(&:name), casks]).to eq([["foo"], [baz]])
    end

    context "when the installed caskfile contains invalid JSON", :cask, :no_api do
      before do
        cask = Cask::CaskLoader.from_path(cask_path("outdated/local-caffeine"))
        InstallHelper.stub_cask_installation(cask)
        cask.installed_caskfile&.write("not json")
        write_receipt_tap("homebrew/cask")
      end

      def write_receipt_tap(tap)
        tab = Cask::Cask.new("local-caffeine").tab
        tab.source["tap"] = tap
        tab.write
      end

      it "returns the installed version and tap" do
        _, casks = described_class.new("homebrew/cask/local-caffeine").to_kegs_to_casks(only: :cask)

        expect(casks.map { |cask| [cask.version.to_s, cask.tap] }).to eq([["1.2.2", CoreCaskTap.instance]])
      end

      it "finds a renamed cask installed under its old token" do
        allow(CoreCaskTap.instance).to receive(:cask_reverse_renames).and_return("with-binary" => ["local-caffeine"])

        _, casks = described_class.new("with-binary").to_kegs_to_casks(only: :cask)

        expect(casks.map { |cask| [cask.token, cask.version.to_s] }).to eq([["local-caffeine", "1.2.2"]])
      end

      it "raises an error when it was installed from another tap" do
        write_receipt_tap("third-party/tap")

        expect { described_class.new("homebrew/cask/local-caffeine").to_kegs_to_casks(only: :cask) }
          .to raise_error(Cask::TapCaskUnavailableError)
      end

      it "raises an error when it was installed from another tap and the requested cask is unreadable" do
        write_receipt_tap("third-party/tap")
        setup_unredable_cask "homebrew/cask/local-caffeine"

        expect { described_class.new("homebrew/cask/local-caffeine").to_kegs_to_casks(only: :cask) }
          .to raise_error(Cask::TapCaskUnavailableError)
      end

      it "raises an error when the receipt also contains invalid JSON" do
        Cask::Cask.new("local-caffeine").tab.tabfile&.write("not json")
        Cask::Tab.clear_cache

        expect { described_class.new("local-caffeine").to_kegs_to_casks(only: :cask) }
          .to raise_error(JSON::ParserError)
      end
    end

    context "when another tap's cask is installed under a renamed cask's new token", :cask, :no_api, :trust_store do
      let(:tap) { Tap.fetch("user/apps") }

      before do
        write_test_file(tap.path/"cask_renames.json", JSON.generate("helper-old" => "helper-new"))
        write_test_file(tap.cask_dir/"helper-new.rb", 'cask("helper-new") { version "2.0" }')
        tap.clear_cache
        Homebrew::Trust.trust!(:tap, tap.name)
        stub_install("helper-new", Tap.fetch("other/apps"))
      end

      after { FileUtils.rm_rf tap.path.parent }

      def stub_install(token, tap)
        InstallHelper.stub_cask_installation(Cask::Cask.new(token, tap:, source: "stub") { version "1.0" })
      end

      test_each(%w[helper-old user/apps/helper-old]) do |name|
        it "finds the renamed cask installed under its old token as #{name}" do
          stub_install("helper-old", tap)

          _, casks = described_class.new(name).to_kegs_to_casks(only: :cask)

          expect(casks.map(&:full_name)).to eq(["user/apps/helper-old"])
        end

        it "raises an error for #{name} when the renamed cask is not installed" do
          expect { described_class.new(name).to_kegs_to_casks(only: :cask) }
            .to raise_error(Cask::TapCaskUnavailableError)
        end
      end

      it "raises an error when only another tap's cask is installed under its old token" do
        FileUtils.rm_rf Cask::Caskroom.path/"helper-new"
        stub_install("helper-old", Tap.fetch("other/apps"))

        expect { described_class.new("user/apps/helper-new").to_kegs_to_casks(only: :cask) }
          .to raise_error(Cask::TapCaskUnavailableError)
      end
    end

    context "when an uninstalled cask is in an untrusted tap", :cask, :no_api, :trust_store do
      let(:tap) { Tap.fetch("user/apps") }

      before { write_test_file(tap.cask_dir/"helper.rb", 'cask("helper") { version "1.0" }') }

      after { FileUtils.rm_rf tap.path.parent }

      it "raises the trust error" do
        expect { described_class.new("user/apps/helper").to_kegs_to_casks(only: :cask) }
          .to raise_error(Homebrew::UntrustedTapError, %r{Refusing to load cask user/apps/helper from untrusted tap})
      end
    end
  end

  describe "#homebrew_tap_cask_names" do
    test_each([
      [%w[foo homebrew/cask/local-caffeine], ["homebrew/cask/local-caffeine"]],
      [["foo"], []],
    ]) do |args, names|
      it "selects Homebrew cask names from #{args.inspect}" do
        expect(described_class.new(*args).homebrew_tap_cask_names).to eq(names)
      end
    end
  end

  describe "#to_paths" do
    let(:existing_path) { mktmpdir }

    def formula_path = existing_path/"foo.rb"
    def cask_path = existing_path/"baz.rb"

    before do
      FileUtils.touch [formula_path, cask_path]

      allow(Formulary).to receive(:path).and_call_original
      allow(Cask::CaskLoader).to receive(:path).and_call_original
    end

    it "returns taps, cask formula and existing paths", :aggregate_failures do
      expect(Formulary).to receive(:path).with("foo").and_return(formula_path)
      expect(Cask::CaskLoader).to receive(:path).with("baz").and_return(cask_path)

      expect(described_class.new("homebrew/core", "foo", "baz", existing_path.to_s).to_paths)
        .to eq [Tap.fetch("homebrew/core").path, formula_path, cask_path, existing_path]
    end

    it "returns both cask and formula paths if they exist", :aggregate_failures do
      expect(Formulary).to receive(:path).with("foo").and_return(formula_path)
      expect(Cask::CaskLoader).to receive(:path).with("baz").and_return(cask_path)

      expect(described_class.new("foo", "baz").to_paths).to eq [formula_path, cask_path]
    end

    it "returns only formulae when `only: :formula` is specified", :aggregate_failures do
      expect(Formulary).to receive(:path).with("foo").and_return(formula_path)

      expect(described_class.new("foo",
                                 "baz").to_paths(only: :formula)).to eq [formula_path, Formulary.path("baz")]
    end

    it "returns only casks when `only: :cask` is specified", :aggregate_failures do
      expect(Cask::CaskLoader).to receive(:path).with("foo").and_return(cask_path)

      expect(described_class.new("foo", "baz").to_paths(only: :cask)).to eq [cask_path, Cask::CaskLoader.path("baz")]
    end

    it "returns the files in a tap when `recurse_tap: true` is specified" do
      tap = Tap.fetch("user/repo")
      allow(tap).to receive_messages(formula_files: [formula_path], cask_files: [cask_path])
      paths = { formula: [formula_path], cask: [cask_path], nil => [tap.path] }

      expect(paths.to_h { |only, _| [only, described_class.new("user/repo").to_paths(only:, recurse_tap: true)] })
        .to eq(paths)
    end

    context "when without_api: true" do
      it "returns a bare path for an API-known formula when the tap is not installed" do
        allow(CoreTap.instance).to receive(:installed?).and_return(false)

        require "api"
        allow(Homebrew::API).to receive(:formula_names).and_return(["foo"])
        allow(Homebrew::API::Formula).to receive(:all_formulae).and_return("foo" => {})

        named_args = described_class.new("foo", without_api: true)
        paths = named_args.to_paths

        # to_paths returns a bare expanded path (not the core formula path) because
        # without_api: true sets HOMEBREW_NO_INSTALL_FROM_API=1 which defeats the
        # API name fallback check. The brew edit command works around this by
        # auto-tapping before calling to_paths.
        expect(paths.first.to_s).not_to include("homebrew-core/Formula")
      end
    end
  end

  describe "#to_taps" do
    it "returns taps" do
      taps = described_class.new("homebrew/foo", "bar/baz")
      expect(taps.to_taps.map(&:name)).to eq %w[homebrew/foo bar/baz]
    end

    it "raises an error for invalid tap" do
      taps = described_class.new("homebrew/foo", "barbaz")
      expect { taps.to_taps }.to raise_error(Tap::InvalidNameError, /Invalid tap name/)
    end
  end

  describe "#to_installed_taps" do
    before do
      (HOMEBREW_REPOSITORY/"Library/Taps/homebrew/homebrew-foo").mkpath
    end

    it "returns installed taps" do
      taps = described_class.new("homebrew/foo")
      expect(taps.to_installed_taps.map(&:name)).to eq %w[homebrew/foo]
    end

    it "raises an error for uninstalled tap" do
      taps = described_class.new("homebrew/foo", "bar/baz")
      expect { taps.to_installed_taps }.to raise_error(TapUnavailableError)
    end

    it "raises an error for invalid tap" do
      taps = described_class.new("homebrew/foo", "barbaz")
      expect { taps.to_installed_taps }.to raise_error(Tap::InvalidNameError, /Invalid tap name/)
    end
  end
end
