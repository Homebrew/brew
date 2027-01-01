# typed: true
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "cmd/untap"

RSpec.describe Homebrew::Cmd::Untap do
  it_behaves_like "parseable arguments"

  context "with an installed cask" do
    before do
      setup_test_tap
      tap = Tap.fetch("homebrew", "foo")

      cask_source = <<~RUBY
        cask "testcask" do
          version "1.2.3"
          sha256 :no_check
          url "https://brew.sh/"
        end
      RUBY

      write_test_file(tap.cask_dir/"testcask.rb", cask_source)
      tap.clear_cache

      cask = Cask::CaskLoader::FromContentLoader.new(cask_source, tap:).load(config: nil)
      InstallHelper.install_with_caskfile(cask)
    end

    it "untaps the given tap", :cask, :integration_test do
      expect { brew "untap", "--force", "homebrew/foo" }.to output(/Untapped/).to_stderr.and be_a_success
    end
  end

  it "fails without a traceback when given a formula name" do
    expect { described_class.new(["homebrew/foo/bar"]).run }
      .to output(%r{Error: Invalid tap name: 'homebrew/foo/bar'}).to_stderr
      .and raise_error(SystemExit)
  end

  it "refuses to untap homebrew/core when not installing from the API", :aggregate_failures, :no_api do
    expect(CoreTap.instance).not_to receive(:uninstall)

    expect { described_class.new(["homebrew/core"]).untap(CoreTap.instance) }
      .to output("Error: Cannot untap homebrew/core while `HOMEBREW_NO_INSTALL_FROM_API` is set.\n").to_stderr
  end

  it "untaps homebrew/cask and keeps its installed casks when installing from the API", :cask do
    InstallHelper.stub_cask_installation(Cask::CaskLoader.load("local-caffeine"))
    expect(CoreCaskTap.instance).to receive(:uninstall).with(manual: true)

    described_class.new(["homebrew/cask"]).untap(CoreCaskTap.instance)
  end

  shared_context "with a third-party tap" do
    let(:tap) { Tap.fetch("thirdparty", "foo") }
    let(:keg_path) { HOMEBREW_CELLAR/"testball/1.0" }

    before do
      tap.formula_dir.mkpath
      (tap.formula_dir/"testball.rb").write <<~RUBY
        raise "Tap formula failed to load"
      RUBY

      keg_path.mkpath
      (keg_path/AbstractTab::FILENAME).write <<~JSON
        {"source":{"tap":"homebrew/core"}}
      JSON
    end

    after do
      FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"thirdparty"
    end
  end

  context "with a third-party tap", :trust_store do
    include_context "with a third-party tap"

    test_each([nil, "--force"].product([true, false])) do |flag, trusted|
      context "with a same-named keg, flag #{flag.inspect} and trusted=#{trusted}" do
        before { Homebrew::Trust.trust!(:tap, tap) if trusted }

        it "untaps and keeps the keg from another tap" do
          aggregate_failures do
            expect(tap).to receive(:uninstall).with(manual: true)

            described_class.new([flag, tap.name].compact).run

            expect(keg_path).to exist
          end
        end
      end

      context "with an unloadable formula, flag #{flag.inspect} and trusted=#{trusted}" do
        before do
          Homebrew::Trust.trust!(:tap, tap) if trusted
          (keg_path/AbstractTab::FILENAME).write <<~JSON
            {"source":{"tap":"#{tap.name}"}}
          JSON
          allow(Homebrew::Ask).to receive(:confirm?).with(action: "changes").and_return(true)
        end

        it "uninstalls the keg" do
          aggregate_failures do
            expect(tap).to receive(:uninstall).with(manual: true)

            described_class.new([flag, tap.name].compact).run

            expect(keg_path).not_to exist
          end
        end
      end
    end

    test_each([true, false]) do |current_name_installed|
      context "with current_name_installed=#{current_name_installed}" do
        let(:former_keg_path) { HOMEBREW_CELLAR/"old-testball/1.0" }

        before do
          (tap.path/"formula_renames.json").write <<~JSON
            {"old-testball":"testball"}
          JSON
          FileUtils.rm_rf keg_path.parent unless current_name_installed

          former_keg_path.mkpath
          (former_keg_path/AbstractTab::FILENAME).write <<~JSON
            {"source":{"tap":"#{tap.name}"}}
          JSON
        end

        it "force-uninstalls former-name kegs" do
          aggregate_failures do
            expect(tap).to receive(:uninstall).with(manual: true)

            described_class.new(["--force", tap.name]).run

            expect([former_keg_path.exist?, keg_path.exist?]).to eq([false, current_name_installed])
          end
        end
      end
    end

    test_each([[:runtime, "by"], [:build, "to build"]]) do |type, required|
      context "with a linked keg from a tap whose formula cannot be loaded" do
        before do
          Homebrew::Trust.trust!(:tap, tap)
          (tap.formula_dir/"testball.rb").atomic_write "exit 1"
          (CoreTap.instance.formula_dir/"testball.rb").write <<~RUBY
            class Testball < Formula
              url "https://brew.sh/testball-1.0.tar.gz"
            end
          RUBY
          keg = Keg.new(keg_path)
          keg.tab.tap = tap
          keg.tab.write
          keg.optlink

          dependent_prefix = HOMEBREW_CELLAR/"dependent/1.0"
          (dependent_prefix/".brew").mkpath
          (dependent_prefix/".brew/dependent.rb").write <<~RUBY
            class Dependent < Formula
              url "https://brew.sh/dependent-1.0.tar.gz"
              depends_on "#{tap}/testball" => :build
            end
          RUBY
          runtime_dependencies = []
          runtime_dependencies << { full_name: "#{tap}/testball" } if type == :runtime
          (dependent_prefix/AbstractTab::FILENAME).write JSON.generate(homebrew_version:     HOMEBREW_VERSION,
                                                                       runtime_dependencies:)
        end

        it "keeps a broken #{type} dependency of another installed formula" do
          aggregate_failures do
            expect { described_class.new(["--force", tap.name]).run }
              .to output(/Refusing to uninstall.*testball.*required #{required} dependent/m).to_stderr
            expect(keg_path).to exist
          end
        end
      end
    end

    it "does not untap while an untrusted installation remains", :aggregate_failures do
      (keg_path/AbstractTab::FILENAME).write <<~JSON
        {"source":{"tap":"#{tap.name}"}}
      JSON
      allow(Homebrew::Uninstall).to receive(:uninstall_kegs)
      expect(tap).not_to receive(:uninstall)

      expect { described_class.new(["--force", tap.name]).run }
        .to output(%r{Failed to fully uninstall formulae from thirdparty/foo}).to_stderr
    end

    test_each([nil, "--force"]) do |flag|
      context "with an unloadable pinned keg and flag #{flag.inspect}" do
        before do
          Homebrew::Trust.trust!(:tap, tap)
          (keg_path/AbstractTab::FILENAME).atomic_write JSON.generate(source: { tap: tap.name })
        end

        it "requires force to remove the keg" do
          pin = HOMEBREW_PINNED_KEGS/"testball"
          pin.make_relative_symlink(keg_path)
          allow(Homebrew::Ask).to receive(:confirm?).and_return(true)

          described_class.new([flag, tap.name].compact).run

          expect([keg_path.exist?, pin.symlink?, tap.installed?]).to all(eq(flag.nil?))
        end
      end
    end
  end

  context "with a trusted cask", :cask, :trust_store do
    include_context "with a third-party tap"

    it "asks before removing an installed cask whose current recipe is dynamic", :aggregate_failures do
      Homebrew::Trust.trust!(:tap, tap)
      ENV["HOMEBREW_DEVELOPER"] = nil
      file = write_test_file(tap.cask_dir/"demo.rb", <<~RUBY)
        cask "demo" do
          version "1.0"
          url "https://example.org/demo.zip"
        end
      RUBY
      InstallHelper.stub_cask_installation(Cask::CaskLoader.load("#{tap}/demo"))
      file.write(file.read.sub('version "1.0"', 'version "2.0".freeze'))

      expect(Homebrew::Ask).to receive(:confirm?).with(action: "changes").and_return(false)
      described_class.new([tap.name]).run
      expect(tap).to be_installed
    end

    it "runs the installed uninstall block when forced" do
      Homebrew::Trust.trust!(:tap, tap)
      ENV["HOMEBREW_DEVELOPER"] = nil
      Homebrew.raise_deprecation_exceptions = false
      marker = mktmpdir/"removed"
      write_test_file(tap.cask_dir/"demo.rb", <<~RUBY)
        cask "demo" do
          version "1.0"
          url "https://example.org/demo.zip"

          uninstall_postflight do
            File.write(#{marker.to_s.inspect}, "removed")
          end
        end
      RUBY
      InstallHelper.stub_cask_installation(Cask::CaskLoader.load("#{tap}/demo"))

      described_class.new(["--force", tap.name]).run

      expect(marker).to exist
    end
  end

  context "with a third-party tap and installed cask", :cask, :trust_store do
    include_context "with a third-party tap"

    let!(:cask) do
      cask_file = tap.cask_dir/"local-caffeine.rb"
      cask_file.dirname.mkpath
      FileUtils.cp cask_path("local-caffeine"), cask_file
      Homebrew::Trust.trust!(:tap, tap)
      cask = Cask::CaskLoader.load("#{tap}/local-caffeine")
      Cask::Installer.new(cask).install
      Homebrew::Trust.untrust!(:tap, tap.name)

      cask_file.write 'raise "Untrusted tap cask was evaluated"'
      cask
    end

    test_each(%w[json rb]) do |extension|
      context "with installed .#{extension} metadata" do
        before do
          if extension == "rb"
            installed_caskfile = cask.installed_caskfile || raise("Expected installed cask metadata")
            (installed_caskfile.dirname/"local-caffeine.rb").write 'raise "Untrusted installed cask was evaluated"'
            installed_caskfile.unlink
          end
        end

        it "uninstalls the cask after its tap is untrusted" do
          aggregate_failures do
            expect(Homebrew::Ask).to receive(:confirm?).with(action: "changes").and_return(true)
            described_class.new([tap.name]).run
            expect([tap.installed?, cask.installed?,
                    (Pathname(cask.config.appdir)/"Caffeine.app").exist?]).to eq([false] * 3)
          end
        end
      end
    end

    test_each([nil, "--force"]) do |flag|
      context "with a same-named cask and flag #{flag.inspect}" do
        let(:test_cask) { Cask::CaskLoader.load("local-caffeine") }

        before do
          InstallHelper.stub_cask_installation(test_cask)
          tap.cask_dir.mkpath
          (tap.cask_dir/"local-caffeine.rb").write 'raise "Untrusted cask must not be evaluated"'
        end

        it "untaps and keeps the cask from another tap" do
          aggregate_failures do
            expect(tap).to receive(:uninstall).with(manual: true)

            described_class.new([flag, tap.name].compact).run

            expect(test_cask).to be_installed
          end
        end
      end
    end
  end

  context "with packages installed only from the first tap" do
    let(:occupied_tap) { Tap.fetch("homebrew", "foo") }

    let(:empty_tap) { Tap.fetch("homebrew", "bar") }

    let(:cmd) { described_class.new(["homebrew/foo", "homebrew/bar"]) }

    before do
      allow(cmd.args.named).to receive(:to_installed_taps).and_return([occupied_tap, empty_tap])

      allow(cmd).to receive(:installed_formulae_for).with(tap: occupied_tap)
                                                    .and_return({ "homebrew/foo/testball" => [instance_double(Keg)] })
      allow(cmd).to receive(:installed_formulae_for).with(tap: empty_tap).and_return({})
      allow(cmd).to receive(:installed_casks_for).with(tap: occupied_tap).and_return([])
      allow(cmd).to receive(:installed_casks_for).with(tap: empty_tap).and_return([])
    end

    it "continues untapping remaining taps when uninstallation is declined", :aggregate_failures do
      expect(occupied_tap).not_to receive(:uninstall)
      allow(Homebrew::Ask).to receive(:confirm?).with(action: "changes").and_raise(SystemExit)
      expect(empty_tap).to receive(:uninstall).with(manual: true)

      expect { cmd.run }
        .to output(/Refusing to untap.*following installed formulae:/m).to_stderr
        .and output(%r{Would untap homebrew/foo after uninstalling the following formulae.*testball}m).to_stdout
      expect(Homebrew).to have_failed
    ensure
      Homebrew.failed = false
    end
  end

  context "with a formula and cask installed from the same tap" do
    subject(:tap) { Tap.fetch("homebrew", "foo") }

    def rack = HOMEBREW_CELLAR/"testball"
    let(:keg) { instance_double(Keg, rack:, tab: instance_double(Tab, tap:)) }
    let(:cask) { instance_double(Cask::Cask, full_name: "homebrew/foo/testcask", token: "testcask") }

    def formula_name = "homebrew/foo/testball"

    def stub_installed_packages(cmd)
      allow(cmd.args.named).to receive(:to_installed_taps).and_return([tap])
      allow(cmd).to receive(:installed_formulae_for).with(tap:).and_return({ formula_name => [keg] }, {})
      allow(cmd).to receive(:installed_casks_for).with(tap:).and_return([cask], [])
    end

    context "with installed packages" do
      let(:uninstall_kegs_call) do
        receive(:uninstall_kegs).with({ rack => [keg] }, casks: [cask], force: false, named_args:).ordered
      end

      let(:command) { described_class.new(["homebrew/foo"]) }

      let(:named_args) { [formula_name, cask.full_name] }

      before do
        stub_installed_packages(command)
        allow(Homebrew::Ask).to receive(:confirm?).with(action: "changes").and_return(true)
      end

      it "lists them before offering to uninstall them and untap", :aggregate_failures do
        expect(Cask::Uninstall).to receive(:check_dependent_casks).with(cask, named_args:).ordered
        expect(Homebrew::Uninstall).to uninstall_kegs_call
        expect(Cask::Uninstall).to receive(:uninstall_casks).with(cask, force: false)
        expect(tap).to receive(:uninstall).with(manual: true)

        expect { command.run }.to output(<<~EOS).to_stdout
          ==> Would untap homebrew/foo after uninstalling the following formulae and casks:
          homebrew/foo/testball
          homebrew/foo/testcask
        EOS
      end

      it "only warns developers about them before untapping", :aggregate_failures do
        ENV["HOMEBREW_DEVELOPER"] = "1"
        expect(Homebrew::Uninstall).not_to receive(:uninstall_kegs)
        expect(tap).to receive(:uninstall).with(manual: true)

        expect { command.run }.to output(<<~EOS).to_stderr
          Warning: Untapping homebrew/foo even though it contains the following installed formulae and casks:
          homebrew/foo/testball
          homebrew/foo/testcask
        EOS
      end
    end

    context "with --force" do
      let(:cmd) { described_class.new(["--force", "homebrew/foo"]) }

      let(:named_args) { [formula_name, cask.full_name] }

      let(:uninstall_kegs) do
        receive(:uninstall_kegs).with({ rack => [keg] }, casks: [cask], force: true, named_args:).ordered
      end

      before { stub_installed_packages(cmd) }

      it "uninstalls packages before untapping", :aggregate_failures do
        expect(Cask::Uninstall).to receive(:check_dependent_casks).with(cask, named_args:).ordered
        expect(Homebrew::Uninstall).to uninstall_kegs
        expect(Cask::Uninstall).to receive(:uninstall_casks).with(cask, force: true).ordered
        expect(tap).to receive(:uninstall).with(manual: true).ordered
        cmd.run
      end

      it "untaps without prompting or printing a preview", :aggregate_failures do
        allow(Cask::Uninstall).to receive_messages(check_dependent_casks: nil, uninstall_casks: nil)
        allow(Homebrew::Uninstall).to receive(:uninstall_kegs)
        expect(Homebrew::Ask).not_to receive(:confirm?)
        expect(tap).to receive(:uninstall).with(manual: true)
        expect { cmd.run }.not_to output.to_stdout
      end

      it "does not untap when a cask cannot be uninstalled", :aggregate_failures do
        allow(Cask::Uninstall).to receive(:check_dependent_casks)
        allow(Homebrew::Uninstall).to receive(:uninstall_kegs)
        allow(Cask::Uninstall).to receive(:uninstall_casks).and_raise("uninstall failed")
        expect(tap).not_to receive(:uninstall)

        expect { cmd.run }.to output("Error: uninstall failed\n").to_stderr
      end
    end
  end

  context "when an installation remains" do
    let!(:test_tap) { Tap.fetch("homebrew", "foo") }

    let(:cmd) { described_class.new(["homebrew/foo"]) }

    before do
      cask = instance_double(Cask::Cask, full_name: "homebrew/foo/testcask", token: "testcask")

      allow(cmd.args.named).to receive(:to_installed_taps).and_return([test_tap])
      allow(cmd).to receive(:installed_formulae_for).with(tap: test_tap).and_return({}, {})
      allow(cmd).to receive(:installed_casks_for).with(tap: test_tap).and_return([cask], [cask])
      allow(Homebrew::Ask).to receive(:confirm?).with(action: "changes").and_return(true)
      allow(Homebrew::Uninstall).to receive(:uninstall_kegs)
      allow(Cask::Uninstall).to receive_messages(check_dependent_casks: nil, uninstall_casks: nil)
    end

    it "does not untap", :aggregate_failures do
      expect(test_tap).not_to receive(:uninstall)

      expect { cmd.run }.to output(%r{Failed to fully uninstall casks from homebrew/foo}).to_stderr
      expect(Homebrew).to have_failed
    end
  end

  describe "#installed_formulae_for" do
    shared_examples "finds installed formulae in tap", :no_api do
      def load_formula(name:, with_formula_file: false, mock_install: false)
        formula = if with_formula_file
          path = Formulary.find_formula_in_tap(name, subject)
          path.dirname.mkpath
          path.write <<~RUBY
            class #{Formulary.class_s(name)} < Formula
              url "https://brew.sh/#{name}-1.0.tgz"
            end
          RUBY
          subject.clear_cache
          Formulary.from_path(path)
        else
          formula(name, tap: subject) do
            T.bind(self, T.class_of(Formula))
            url "https://brew.sh/#{name}-1.0.tgz"
          end
        end

        if mock_install
          keg_path = HOMEBREW_CELLAR/name/"1.2.3"
          keg_path.mkpath

          tab_path = keg_path/AbstractTab::FILENAME
          tab_path.write <<~JSON
            {
              "source": {
                "tap": "#{subject}"
              }
            }
          JSON
        end

        formula
      end

      let!(:currently_installed_formula) do
        load_formula(name: "current_install", with_formula_file: true, mock_install: true)
      end

      before do
        # Formula that is available from a subject but not installed.
        load_formula(name: "no_install", with_formula_file: true)

        # Formula that was installed from a subject but is no longer available from that subject.
        load_formula(name: "legacy_install", mock_install: true)

        subject.clear_cache
      end

      it "returns the expected formulae" do
        expect(described_class.new(%w[arg1]).installed_formulae_for(tap: subject).keys)
          .to eq([currently_installed_formula.full_name])
      end

      it "includes installed formulae with invalid specs" do
        path = Formulary.find_formula_in_tap("invalid-spec", subject)
        path.dirname.mkpath
        path.write <<~RUBY
          class InvalidSpec < Formula
          end
        RUBY
        keg_path = HOMEBREW_CELLAR/"invalid-spec"/"1.2.3"
        keg_path.mkpath

        (keg_path/AbstractTab::FILENAME).write <<~JSON
          {
            "source": {
              "tap": "#{subject}"
            }
          }
        JSON
        subject.clear_cache

        expect(described_class.new(%w[arg1]).installed_formulae_for(tap: subject).keys)
          .to contain_exactly(currently_installed_formula.full_name, subject.formula_file_to_name(path))
      end
    end

    context "with core tap" do
      subject(:tap) { CoreTap.instance }

      include_examples "finds installed formulae in tap"
    end

    context "with non-core tap" do
      subject(:tap) { Tap.fetch("homebrew", "foo") }

      before do
        tap.formula_dir.mkpath
      end

      include_examples "finds installed formulae in tap"
    end
  end

  describe "#installed_casks_for", :cask do
    shared_examples "finds installed casks in tap", :no_api do
      def load_cask(token:, with_cask_file: false, mock_install: false, deprecated: false, tap: subject)
        deprecation = deprecated ? "raise MethodDeprecatedError" : ""
        cask_source = <<~RUBY
          cask '#{token}' do
            version "1.2.3"
            sha256 :no_check

            url 'https://brew.sh/'

            #{deprecation}
          end
        RUBY

        if with_cask_file
          cask_path = subject.cask_dir/"#{token}.rb"
          cask_path.parent.mkpath
          cask_path.write cask_source
        end

        return if deprecated

        cask_loader = Cask::CaskLoader::FromContentLoader.new(cask_source, tap:)
        cask = cask_loader.load(config: nil)

        InstallHelper.stub_cask_installation(cask) if mock_install

        cask
      end

      let!(:currently_installed_cask) do
        load_cask(token: "current_install", with_cask_file: true, mock_install: true)
      end

      before do
        # Cask that is available from a subject but not installed.
        load_cask(token: "no_install", with_cask_file: true)

        # Cask that was installed from a subject but is no longer available from that subject.
        load_cask(token: "legacy_install", mock_install: true)

        # Cask that uses deprecated method.
        load_cask(token: "deprecated_method", with_cask_file: true, deprecated: true)
      end

      it "returns the expected casks" do
        expect(described_class.new(%w[arg1]).installed_casks_for(tap: subject)).to eq([currently_installed_cask])
      end

      it "excludes casks installed from another tap" do
        load_cask(token: "other_tap_install", with_cask_file: true, mock_install: true,
                  tap: subject.core_cask_tap? ? Tap.fetch("homebrew", "bar") : CoreCaskTap.instance)

        expect(described_class.new(%w[arg1]).installed_casks_for(tap: subject)).to eq([currently_installed_cask])
      end

      it "excludes installed casks whose current definition uses a deprecated method" do
        (subject.cask_dir/"current_install.rb").write <<~RUBY
          cask "current_install" do
            raise MethodDeprecatedError
          end
        RUBY

        expect(described_class.new(%w[arg1]).installed_casks_for(tap: subject)).to be_empty
      end

      it "excludes installed casks without a receipt" do
        (currently_installed_cask.metadata_main_container_path/AbstractTab::FILENAME).unlink

        expect(described_class.new(%w[arg1]).installed_casks_for(tap: subject)).to be_empty
      end
    end

    context "with core cask tap" do
      subject(:tap) { CoreCaskTap.instance }

      include_examples "finds installed casks in tap"
    end

    context "with non-core cask tap" do
      subject(:tap) { Tap.fetch("homebrew", "foo") }

      include_examples "finds installed casks in tap"
    end
  end
end
