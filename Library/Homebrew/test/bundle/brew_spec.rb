# typed: true
# frozen_string_literal: true

require "bundle"
require "bundle/brew"
require "bundle/brew_services"
require "tsort"
require "formula"
require "tab"
require "trust"
require "utils/bottles"

RSpec.describe Homebrew::Bundle::Brew do
  describe "dumping" do
    subject(:dumper) { described_class }

    let(:foo) do
      instance_double(Formula,
                      name:                   "foo",
                      desc:                   "foobar",
                      oldnames:               ["oldfoo"],
                      full_name:              "qux/quuz/foo",
                      any_version_installed?: true,
                      aliases:                ["foobar"],
                      runtime_dependencies:   [],
                      deps:                   [],
                      conflicts:              [],
                      any_installed_prefix:   nil,
                      linked?:                false,
                      keg_only?:              true,
                      pinned?:                false,
                      outdated?:              false,
                      stable:                 instance_double(SoftwareSpec, bottle_defined?: false, bottled?: false),
                      tap:                    instance_double(Tap, official?: false))
    end
    let(:foo_hash) do
      {
        aliases:                ["foobar"],
        any_version_installed?: true,
        args:                   [],
        bottle:                 false,
        bottled:                false,
        conflicts_with:         [],
        dependencies:           [],
        desc:                   "foobar",
        full_name:              "qux/quuz/foo",
        installed_on_request?:  true,
        link?:                  nil,
        name:                   "foo",
        oldnames:               ["oldfoo"],
        outdated?:              false,
        pinned?:                false,
        version:                nil,
        official_tap:           false,
      }
    end
    let(:bar) do
      linked_keg = Pathname("/usr/local").join("var").join("homebrew").join("linked").join("bar")
      instance_double(Formula,
                      name:                   "bar",
                      desc:                   "barfoo",
                      oldnames:               [],
                      full_name:              "bar",
                      any_version_installed?: true,
                      aliases:                [],
                      runtime_dependencies:   [],
                      deps:                   [],
                      conflicts:              [],
                      any_installed_prefix:   nil,
                      linked?:                true,
                      keg_only?:              false,
                      pinned?:                true,
                      outdated?:              true,
                      linked_keg:,
                      stable:                 instance_double(SoftwareSpec, bottle_defined?: true, bottled?: true),
                      tap:                    instance_double(Tap, official?: true),
                      bottle_hash:            {
                        cellar: ":any",
                        files:  {
                          big_sur: {
                            sha256: "abcdef",
                            url:    "https://brew.sh//foo-1.0.big_sur.bottle.tar.gz",
                          },
                        },
                      })
    end
    let(:bar_hash) do
      {
        aliases:                [],
        any_version_installed?: true,
        args:                   [],
        bottle:                 {
          cellar: ":any",
          files:  {
            big_sur: {
              sha256: "abcdef",
              url:    "https://brew.sh//foo-1.0.big_sur.bottle.tar.gz",
            },
          },
        },
        bottled:                true,
        conflicts_with:         [],
        dependencies:           [],
        desc:                   "barfoo",
        full_name:              "bar",
        installed_on_request?:  false,
        link?:                  nil,
        name:                   "bar",
        oldnames:               [],
        outdated?:              true,
        pinned?:                true,
        version:                "1.0",
        official_tap:           true,
      }
    end
    let(:baz) do
      instance_double(Formula,
                      name:                   "baz",
                      desc:                   "",
                      oldnames:               [],
                      full_name:              "bazzles/bizzles/baz",
                      any_version_installed?: true,
                      aliases:                [],
                      runtime_dependencies:   [instance_double(Dependency, name: "bar")],
                      deps:                   [instance_double(Dependency, name: "bar", build?: true)],
                      conflicts:              [],
                      any_installed_prefix:   nil,
                      linked?:                false,
                      keg_only?:              false,
                      pinned?:                false,
                      outdated?:              false,
                      stable:                 instance_double(SoftwareSpec, bottle_defined?: false, bottled?: false),
                      tap:                    instance_double(Tap, official?: false))
    end
    let(:baz_hash) do
      {
        aliases:                [],
        any_version_installed?: true,
        args:                   [],
        bottle:                 false,
        bottled:                false,
        conflicts_with:         [],
        dependencies:           ["bar"],
        desc:                   "",
        full_name:              "bazzles/bizzles/baz",
        installed_on_request?:  true,
        link?:                  false,
        name:                   "baz",
        oldnames:               [],
        outdated?:              false,
        pinned?:                false,
        version:                nil,
        official_tap:           false,
      }
    end

    def formula_double_depending_on(name, dependency, installed_on_request: true)
      keg = instance_double(Pathname, realpath: Pathname("/usr/local/Cellar/#{name}/1.0"))
      allow(Tab).to receive(:for_keg).with(keg).and_return(
        instance_double(Tab, installed_on_request:, installed_on_request_present?: true,
                            poured_from_bottle: false, runtime_dependencies: nil, used_options: []),
      )
      instance_double(Formula,
                      name:,
                      desc:                   name,
                      oldnames:               [],
                      full_name:              name,
                      any_version_installed?: true,
                      aliases:                [],
                      runtime_dependencies:   [instance_double(Dependency, name: dependency)],
                      deps:                   [],
                      conflicts:              [],
                      any_installed_prefix:   keg,
                      linked?:                false,
                      keg_only?:              true,
                      pinned?:                false,
                      outdated?:              false,
                      stable:                 instance_double(SoftwareSpec, bottle_defined?: false, bottled?: false),
                      tap:                    instance_double(Tap, official?: false))
    end

    before do
      described_class.reset!
    end

    describe "#formulae" do
      it "returns an empty array when no formulae are installed" do
        expect(dumper.formulae).to be_empty
      end
    end

    describe "#formulae_by_full_name" do
      it "returns an empty hash when no formulae are installed" do
        expect(dumper.formulae_by_full_name).to eql({})
      end

      it "returns an empty hash for an unavailable formula" do
        expect(Formula).to receive(:[]).with("bar").and_raise(FormulaUnavailableError.new("bar"))
        expect(dumper.formulae_by_full_name("bar")).to eql({})
      end

      it "warns and continues on cyclic dependencies instead of exiting" do
        cyclic_foo = formula_double_depending_on("foo", "bar")
        cyclic_bar = formula_double_depending_on("bar", "foo")
        expect(Formula).to receive(:installed).and_return([cyclic_foo, cyclic_bar])

        expect { dumper.formulae_by_full_name }.to output(/found a circular dependency/).to_stderr
        expect(dumper.formulae.map { |f| f[:full_name] }).to contain_exactly("foo", "bar")
      end

      test_each([
        [true, true, "brew install bar foo"],
        [false, false, "brew install --as-dependency bar foo"],
        [true, false, "brew install foo\n  brew install --as-dependency bar"],
        [false, true, "brew install bar\n  brew install --as-dependency foo"],
      ]) do |foo_requested, bar_requested, install_commands|
        it "preserves dependency status with foo requested: #{foo_requested} and bar requested: #{bar_requested}" do
          allow(Formula).to receive(:installed).and_return([
            formula_double_depending_on("foo", "bar", installed_on_request: foo_requested),
            formula_double_depending_on("bar", "foo", installed_on_request: bar_requested),
          ])

          expect { dumper.formulae_by_full_name }.to output(<<~EOS).to_stderr
            Warning: Formulae dependency graph sorting found a circular dependency:
              bar, foo
            This is usually caused by stale dependency data in installed keg tabs.
            If it persists, run the following commands and try again:
              brew update
              brew uninstall --ignore-dependencies --force bar foo
              #{install_commands}
          EOS
        end
      end

      it "returns a hash for a formula" do
        expect(Formula).to receive(:[]).with("qux/quuz/foo").and_return(foo)
        expect(dumper.formulae_by_full_name("qux/quuz/foo")).to eql(foo_hash)
      end

      it "keeps only formula names from a tab's runtime dependencies" do
        full_names = ["/usr/local/Cellar/bar/1.0/libexec/evil.rb", "evil.rb", "file:///evil.rb", "../evil", 1,
                      "qux/quuz/foo", "baz"]
        expect(Formula).to receive(:[]).with("bar").and_return(bar)
        expect(bar.linked_keg).to receive(:realpath).and_return(instance_double(Pathname, basename: "1.0"))
        expect(Tab).to receive(:for_keg).with(bar.linked_keg).and_return(
          instance_double(Tab,
                          installed_on_request:          false,
                          installed_on_request_present?: true,
                          poured_from_bottle:            true,
                          runtime_dependencies:          full_names.map { |full_name| { "full_name" => full_name } },
                          used_options:                  []),
        )
        expect(dumper.formulae_by_full_name("bar")[:dependencies]).to eq(["qux/quuz/foo", "baz"])
      end

      it "treats a keg without an install receipt as installed on request" do
        expect(Formula).to receive(:[]).with("bar").and_return(bar)
        expect(bar.linked_keg).to receive(:realpath).and_return(instance_double(Pathname, basename: "1.0"))
        expect(Tab).to receive(:for_keg).with(bar.linked_keg).and_return(
          instance_double(Tab,
                          installed_on_request:          false,
                          installed_on_request_present?: false,
                          poured_from_bottle:            true,
                          runtime_dependencies:          [],
                          used_options:                  []),
        )
        expect(dumper.formulae_by_full_name("bar")[:installed_on_request?]).to be(true)
      end

      it "returns an array for all formulae" do
        expect(Formula).to receive(:installed).and_return([foo, bar, baz])
        expect(bar.linked_keg).to receive(:realpath).and_return(instance_double(Pathname, basename: "1.0"))
        expect(Tab).to receive(:for_keg).with(bar.linked_keg).and_return(
          instance_double(Tab,
                          installed_on_request:          false,
                          installed_on_request_present?: true,
                          poured_from_bottle:            true,
                          runtime_dependencies:          [],
                          used_options:                  []),
        )
        expect(dumper.formulae_by_full_name).to eql({
          "bar"                 => bar_hash,
          "qux/quuz/foo"        => foo_hash,
          "bazzles/bizzles/baz" => baz_hash,
        })
      end
    end

    describe "#formulae_by_name" do
      it "returns a hash for a formula" do
        expect(Formula).to receive(:[]).with("foo").and_return(foo)
        expect(dumper.formulae_by_name("foo")).to eql(foo_hash)
      end
    end

    describe "#dump" do
      it "returns a dump string with installed formulae" do
        allow(Homebrew::Bundle::Brew::Services).to receive(:started_services).and_return([])
        allow(Homebrew::Trust).to receive(:trusted_entries).with(:formula).and_return(["bazzles/bizzles/baz"])

        expect(Formula).to receive(:installed).and_return([foo, bar, baz])
        expect(bar.linked_keg).to receive(:realpath).and_return(instance_double(Pathname, basename: "1.0"))
        expect(Tab).to receive(:for_keg).with(bar.linked_keg).and_return(
          instance_double(Tab,
                          installed_on_request:          true,
                          installed_on_request_present?: true,
                          poured_from_bottle:            true,
                          runtime_dependencies:          [],
                          used_options:                  []),
        )
        expected = <<~RUBY
          # barfoo
          brew "bar", pin: true
          brew "bazzles/bizzles/baz", link: false, trusted: true
          # foobar
          brew "qux/quuz/foo"
        RUBY
        expect(dumper.dump(describe: true)).to eql(expected.chomp)
      end
    end

    describe "#formula_aliases" do
      it "returns an empty string when no formulae are installed" do
        expect(dumper.formula_aliases).to eql({})
      end

      it "returns a hash with installed formulae aliases" do
        expect(Formula).to receive(:installed).and_return([foo, bar, baz])
        expect(dumper.formula_aliases).to eql({
          "qux/quuz/foobar" => "qux/quuz/foo",
          "foobar"          => "qux/quuz/foo",
        })
      end
    end

    describe "#formula_oldnames" do
      it "returns an empty string when no formulae are installed" do
        expect(dumper.formula_oldnames).to eql({})
      end

      it "returns a hash with installed formulae old names" do
        expect(Formula).to receive(:installed).and_return([foo, bar, baz])
        expect(dumper.formula_oldnames).to eql({
          "qux/quuz/oldfoo" => "qux/quuz/foo",
          "oldfoo"          => "qux/quuz/foo",
        })
      end
    end
  end

  describe "installing" do
    let(:formula_name) { "mysql" }
    let(:options) { { args: ["with-option"] } }
    let(:installer) { described_class.new(formula_name, options) }

    before do
      # Clear the class-level formula cache so a hash memoised by an earlier
      # example (e.g. without conflicts) doesn't leak into this one.
      described_class.reset!

      # don't try to load gcc/glibc
      allow(DevelopmentTools).to receive_messages(needs_libc_formula?: false, needs_compiler_formula?: false)

      stub_formula_loader formula(formula_name) {
        T.bind(self, T.class_of(Formula))
        url "mysql-1.0"
      }
    end

    context "when the formula is installed" do
      before do
        allow_any_instance_of(described_class).to receive(:installed?).and_return(true)
      end

      context "with a true start_service option" do
        before do
          allow_any_instance_of(described_class).to receive(:install_change_state!).and_return(true)
          allow_any_instance_of(described_class).to receive(:installed?).and_return(true)
          allow(Homebrew::Bundle).to receive(:brew).with("link", formula_name, verbose: false).and_return(true)
        end

        context "when service is already running" do
          before do
            allow(Homebrew::Bundle::Brew::Services).to receive(:started?).with(formula_name).and_return(true)
          end

          it "does not restart a running service after installation" do
            expect(Homebrew::Bundle::Brew::Services).not_to receive(:start)
            described_class.preinstall!(formula_name, start_service: true)
            described_class.install!(formula_name, start_service: true)
          end

          it "does not restart a running service when installation is skipped" do
            expect(Homebrew::Bundle::Brew::Services).not_to receive(:start)
            described_class.install!(formula_name, preinstall: false, start_service: true)
          end
        end

        context "when service is not running" do
          before do
            allow(Homebrew::Bundle::Brew::Services).to receive(:started?).with(formula_name).and_return(false)
          end

          it "starts the service after installation" do
            expect(Homebrew::Bundle::Brew::Services).to \
              receive(:start).with(formula_name, file: nil, verbose: false).and_return(true)
            described_class.preinstall!(formula_name, start_service: true)
            described_class.install!(formula_name, start_service: true)
          end

          it "starts the service when installation is skipped" do
            expect(Homebrew::Bundle::Brew::Services).to \
              receive(:start).with(formula_name, file: nil, verbose: false).and_return(true)
            described_class.install!(formula_name, preinstall: false, start_service: true)
          end
        end
      end

      context "with an always restart_service option" do
        before do
          allow_any_instance_of(described_class).to receive(:install_change_state!).and_return(true)
          allow_any_instance_of(described_class).to receive(:installed?).and_return(true)
          allow(Homebrew::Bundle).to receive(:brew).with("link", formula_name, verbose: false).and_return(true)
        end

        context "with a successful installation" do
          it "restart service" do
            expect(Homebrew::Bundle::Brew::Services).to \
              receive(:restart).with(formula_name, file: nil, verbose: false).and_return(true)
            described_class.preinstall!(formula_name, restart_service: :always)
            described_class.install!(formula_name, restart_service: :always)
          end
        end

        context "with a skipped installation" do
          it "restart service" do
            expect(Homebrew::Bundle::Brew::Services).to \
              receive(:restart).with(formula_name, file: nil, verbose: false).and_return(true)
            described_class.install!(formula_name, preinstall: false, restart_service: :always)
          end
        end
      end

      context "when the link option is true" do
        before do
          allow_any_instance_of(described_class).to receive(:install_change_state!).and_return(true)
        end

        it "links formula" do
          allow_any_instance_of(described_class).to receive(:linked?).and_return(false)
          expect(Homebrew::Bundle).to receive(:system).with(HOMEBREW_BREW_FILE, "link", "mysql",
                                                            verbose: false).and_return(true)
          described_class.preinstall!(formula_name, link: true)
          described_class.install!(formula_name, link: true)
        end

        it "force-links keg-only formula" do
          allow_any_instance_of(described_class).to receive(:linked?).and_return(false)
          allow_any_instance_of(described_class).to receive(:keg_only?).and_return(true)
          expect(Homebrew::Bundle).to receive(:system).with(HOMEBREW_BREW_FILE, "link", "--force", "mysql",
                                                            verbose: false).and_return(true)
          described_class.preinstall!(formula_name, link: true)
          described_class.install!(formula_name, link: true)
        end
      end

      context "when the link option is :overwrite" do
        before do
          allow_any_instance_of(described_class).to receive(:install_change_state!).and_return(true)
        end

        it "overwrite links formula" do
          allow_any_instance_of(described_class).to receive(:linked?).and_return(false)
          expect(Homebrew::Bundle).to receive(:system).with(HOMEBREW_BREW_FILE, "link", "--overwrite", "mysql",
                                                            verbose: false).and_return(true)
          described_class.preinstall!(formula_name, link: :overwrite)
          described_class.install!(formula_name, link: :overwrite)
        end
      end

      context "when the link option is false" do
        before do
          allow_any_instance_of(described_class).to receive(:install_change_state!).and_return(true)
        end

        it "unlinks formula" do
          allow_any_instance_of(described_class).to receive(:linked?).and_return(true)
          expect(Homebrew::Bundle).to receive(:system).with(HOMEBREW_BREW_FILE, "unlink", "mysql",
                                                            verbose: false).and_return(true)
          described_class.preinstall!(formula_name, link: false)
          described_class.install!(formula_name, link: false)
        end
      end

      context "when the link option is nil and formula is unlinked and not keg-only" do
        before do
          allow_any_instance_of(described_class).to receive(:install_change_state!).and_return(true)
          allow_any_instance_of(described_class).to receive(:linked?).and_return(false)
          allow_any_instance_of(described_class).to receive(:keg_only?).and_return(false)
        end

        it "links formula" do
          expect(Homebrew::Bundle).to receive(:system).with(HOMEBREW_BREW_FILE, "link", "mysql",
                                                            verbose: false).and_return(true)
          described_class.preinstall!(formula_name, link: nil)
          described_class.install!(formula_name, link: nil)
        end
      end

      context "when the link option is nil and formula is linked and keg-only" do
        before do
          allow_any_instance_of(described_class).to receive(:install_change_state!).and_return(true)
          allow_any_instance_of(described_class).to receive(:linked?).and_return(true)
          allow_any_instance_of(described_class).to receive(:keg_only?).and_return(true)
        end

        it "unlinks formula" do
          expect(Homebrew::Bundle).to receive(:system).with(HOMEBREW_BREW_FILE, "unlink", "mysql",
                                                            verbose: false).and_return(true)
          described_class.preinstall!(formula_name, link: nil)

          described_class.install!(formula_name, link: nil)
        end
      end

      context "when the conflicts_with option is provided" do
        before do
          stub_formula_loader formula(formula_name) {
            T.bind(self, T.class_of(Formula))
            url "mysql-1.0"
            conflicts_with "mysql55"
          }
          allow(described_class).to receive(:formula_installed?).and_return(true)
          allow_any_instance_of(described_class).to receive(:install_formula!).and_return(true)
          allow_any_instance_of(described_class).to receive(:upgrade_formula!).and_return(true)
        end

        it "unlinks conflicts and stops their services" do
          verbose = false
          allow_any_instance_of(described_class).to receive(:linked?).and_return(true)
          expect(Homebrew::Bundle).to receive(:system).with(HOMEBREW_BREW_FILE, "unlink", "mysql55",
                                                            verbose:).and_return(true)
          expect(Homebrew::Bundle).to receive(:system).with(HOMEBREW_BREW_FILE, "unlink", "mysql56",
                                                            verbose:).and_return(true)
          expect(Homebrew::Bundle::Brew::Services).to receive(:stop).with("mysql55", verbose:).and_return(true)
          expect(Homebrew::Bundle::Brew::Services).to receive(:stop).with("mysql56", verbose:).and_return(true)
          expect(Homebrew::Bundle::Brew::Services).to receive(:restart).with(formula_name, file:    nil,
                                                                                           verbose:).and_return(true)
          described_class.preinstall!(formula_name, restart_service: :always, conflicts_with: ["mysql56"])
          described_class.install!(formula_name, restart_service: :always, conflicts_with: ["mysql56"])
        end

        it "prints a message" do
          allow_any_instance_of(described_class).to receive(:linked?).and_return(true)
          allow_any_instance_of(described_class).to receive(:puts)
          verbose = true
          expect(Homebrew::Bundle).to receive(:system).with(HOMEBREW_BREW_FILE, "unlink", "mysql55",
                                                            verbose:).and_return(true)
          expect(Homebrew::Bundle).to receive(:system).with(HOMEBREW_BREW_FILE, "unlink", "mysql56",
                                                            verbose:).and_return(true)
          expect(Homebrew::Bundle::Brew::Services).to receive(:stop).with("mysql55", verbose:).and_return(true)
          expect(Homebrew::Bundle::Brew::Services).to receive(:stop).with("mysql56", verbose:).and_return(true)
          expect(Homebrew::Bundle::Brew::Services).to receive(:restart).with(formula_name, file:    nil,
                                                                                           verbose:).and_return(true)
          described_class.preinstall!(formula_name, restart_service: :always, conflicts_with: ["mysql56"],
          verbose: true)
          described_class.install!(formula_name, restart_service: :always, conflicts_with: ["mysql56"],
          verbose: true)
        end
      end

      context "when the postinstall option is provided" do
        before do
          allow_any_instance_of(described_class).to receive(:install_change_state!).and_return(true)
          allow_any_instance_of(described_class).to receive(:installed?).and_return(true)
          allow(Homebrew::Bundle).to receive(:brew).with("link", formula_name, verbose: false).and_return(true)
        end

        context "when formula has changed" do
          before do
            allow_any_instance_of(described_class).to receive(:changed?).and_return(true)
          end

          it "runs the postinstall command" do
            expect(Kernel).to receive(:system).with("custom command").and_return(true)
            described_class.preinstall!(formula_name, postinstall: "custom command")
            described_class.install!(formula_name, postinstall: "custom command")
          end

          it "reports a failure" do
            expect(Kernel).to receive(:system).with("custom command").and_return(false)
            described_class.preinstall!(formula_name, postinstall: "custom command")
            expect(described_class.install!(formula_name, postinstall: "custom command")).to be(false)
          end
        end

        context "when formula has not changed" do
          before do
            allow_any_instance_of(described_class).to receive(:changed?).and_return(false)
          end

          it "does not run the postinstall command" do
            expect(Kernel).not_to receive(:system)
            described_class.preinstall!(formula_name, postinstall: "custom command")
            described_class.install!(formula_name, postinstall: "custom command")
          end
        end
      end

      context "when the version_file option is provided" do
        before do
          Homebrew::Bundle.reset!

          allow_any_instance_of(described_class).to receive(:install_change_state!).and_return(true)
          allow_any_instance_of(described_class).to receive(:installed?).and_return(true)
          allow_any_instance_of(described_class).to receive(:linked?).and_return(true)
        end

        let(:version_file) { "version.txt" }
        let(:version) { "1.0" }

        context "when formula versions are changed and specified by the environment" do
          before do
            allow_any_instance_of(described_class).to receive(:changed?).and_return(false)
            ENV["HOMEBREW_BUNDLE_EXEC_FORMULA_VERSION_#{formula_name.upcase}"] = version
          end

          it "writes the version to the file" do
            expect(File).to receive(:write).with(version_file, "#{version}\n")
            described_class.preinstall!(formula_name, version_file:)
            described_class.install!(formula_name, version_file:)
          end
        end

        context "when using the latest formula" do
          it "writes the version to the file" do
            expect(File).to receive(:write).with(version_file, "#{version}\n")
            described_class.preinstall!(formula_name, version_file:)
            described_class.install!(formula_name, version_file:)
          end
        end
      end
    end

    context "when a formula isn't installed" do
      before do
        allow_any_instance_of(described_class).to receive(:installed?).and_return(false)
        allow_any_instance_of(described_class).to receive(:install_change_state!).and_return(false)
      end

      it "did not call restart service" do
        expect(Homebrew::Bundle::Brew::Services).not_to receive(:restart)
        described_class.preinstall!(formula_name, restart_service: true)
      end
    end

    context "when an installed formula was deleted from its tap", :no_api do
      let(:receipt_tap) { "acme/old" }

      before do
        allow(Formulary).to receive(:loader_for).and_call_original
        (HOMEBREW_CELLAR/"deleted/1.0/.brew").mkpath
        (HOMEBREW_CELLAR/"deleted/1.0/.brew/deleted.rb").write <<~RUBY
          class Deleted < Formula
            url "deleted-1.0"
            keg_only :versioned_formula
          end
        RUBY
        tab = Tab.empty
        tab.tabfile = HOMEBREW_CELLAR/"deleted/1.0"/AbstractTab::FILENAME
        tab.tap = receipt_tap
        tab.write
      end

      it "loads the formula from its keg to check the link status" do
        expect(described_class.link_status_to_check("deleted", { link: true })).to be(true)
      end

      context "when the keg was installed from another tap" do
        let(:receipt_tap) { "other/tools" }

        it "does not load the keg's formula" do
          expect { described_class.link_status_to_check("acme/old/deleted", { link: nil }) }
            .to raise_error(FormulaUnavailableError)
        end
      end

      it "does not load a formula with the same name from another tap" do
        core_formula_path = CoreTap.instance.new_formula_path("deleted")
        core_formula_path.dirname.mkpath
        core_formula_path.write <<~RUBY
          class Deleted < Formula
            url "deleted-1.0"
          end
        RUBY

        expect(described_class.link_status_to_check("acme/old/deleted", { link: nil })).to be(false)
      end
    end

    context "when a formula is requested from another tap" do
      let(:tapped_name) { "thirdparty/tap/mysql" }
      let(:receipt) { HOMEBREW_CELLAR/"mysql/1.0"/AbstractTab::FILENAME }
      let(:installed_tab) { Tab.empty }

      before do
        receipt.dirname.mkpath
        installed_tab.tap = CoreTap.instance
        installed_tab.tabfile = receipt
        installed_tab.write
        allow(described_class).to receive_messages(outdated_formulae: [], pinned_formulae: [],
                                                   formula_oldnames: {}, formula_aliases: {})
        allow_any_instance_of(described_class).to receive_messages(resolve_conflicts!: true, linked?: true,
                                                                   keg_only?: false)
        allow(Tap.fetch("thirdparty/tap")).to receive(:ensure_installed!)
        allow(Homebrew::Bundle).to receive(:brew).and_return(true)
      end

      test_each([false, true]) do |no_upgrade|
        it "does not skip the installed name with no_upgrade: #{no_upgrade}" do
          expect(described_class.preinstall!(tapped_name, no_upgrade:)).to be(true)
        end
      end

      it "reports that it will reinstall the formula" do
        expect(described_class.install_verb(tapped_name)).to eq("Reinstalling")
      end

      test_each([false, true]) do |pin|
        it "reinstalls from the requested tap with pin: #{pin}" do
          expect(Homebrew::Bundle).to receive(:brew)
            .with("reinstall", "--formula", tapped_name, "--with-option", verbose: false)
            .and_return(true)

          described_class.install!(tapped_name, **options, pin:)
        end
      end

      context "when the installed formula is pinned" do
        before do
          allow(described_class).to receive(:pinned_formulae).and_return(["mysql"])
        end

        test_each([false, true]) do |force|
          it "fails with an instruction to unpin the formula (force: #{force})" do
            expect do
              expect(described_class.install!(tapped_name, force:)).to be(false)
            end.to output(/mysql is pinned.*brew unpin --formula mysql/m).to_stderr
          end
        end

        it "does not reinstall or unpin the formula" do
          allow(described_class).to receive(:onoe)

          expect(Homebrew::Bundle).not_to receive(:brew)

          described_class.install!(tapped_name)
        end
      end

      it "checks the requested tap even when upgrades are disabled" do
        expect(described_class.check([
          Homebrew::Bundle::Dsl::Entry.new(:brew, tapped_name),
        ], no_upgrade: true)).to eq(["Formula #{tapped_name} needs to be installed."])
      end

      it "keeps the tap when upgrading an installed formula from that tap" do
        installed_tab.tap = Tap.fetch("thirdparty/tap")
        installed_tab.write

        expect(Homebrew::Bundle).to receive(:brew)
          .with("upgrade", "--formula", tapped_name, verbose: false)
          .and_return(true)

        described_class.install!(tapped_name)
      end

      it "refreshes the installed tap after reinstalling" do
        allow(Homebrew::Bundle).to receive(:brew).with("reinstall", "--formula", tapped_name, verbose: false) do
          reinstalled_tab = Tab.empty
          reinstalled_tab.tap = Tap.fetch("thirdparty/tap")
          receipt.write(reinstalled_tab.to_json)
          true
        end

        described_class.install!(tapped_name)

        expect(described_class.preinstall!(tapped_name, no_upgrade: true)).to be(false)
      end

      test_each(["mysql", "homebrew/core/mysql", "homebrew/homebrew-core/mysql"]) do |name|
        it "skips the installed formula when requested as #{name}" do
          expect(described_class.preinstall!(name)).to be(false)
        end
      end
    end

    context "when the trusted option is true" do
      let(:tapped_name) { "foo/bar/baz" }

      before do
        allow_any_instance_of(described_class).to receive_messages(installed?: false, resolve_conflicts!: true,
                                                                   install_formula!: true)
      end

      it "trusts the formula before installing the tap that loads it" do
        order = []
        tap = instance_double(Tap, ensure_installed!: nil)
        allow(Tap).to receive(:with_formula_name).with(tapped_name).and_return([tap, "baz"])
        allow(tap).to receive(:ensure_installed!) { order << :tap }
        allow(Homebrew::Trust).to receive(:trust!).with(:formula, tapped_name) { order << :trust }
        described_class.install!(tapped_name, trusted: true)
        expect(order).to eq([:trust, :tap])
      end

      it "does not trust an unqualified formula name" do
        allow(Tap).to receive(:with_formula_name).and_return(nil)
        expect(Homebrew::Trust).not_to receive(:trust!)
        described_class.install!("baz", trusted: true)
      end
    end

    describe ".outdated_formulae" do
      it "calls Homebrew" do
        described_class.reset!
        expect(described_class).to receive(:formulae).and_return(
          [
            { name: "a", outdated?: true },
            { name: "b", outdated?: true },
            { name: "c", outdated?: false },
          ],
        )
        expect(described_class.outdated_formulae).to eql(%w[a b])
      end
    end

    describe ".pinned_formulae" do
      it "calls Homebrew" do
        described_class.reset!
        expect(described_class).to receive(:formulae).and_return(
          [
            { name: "a", pinned?: true },
            { name: "b", pinned?: true },
            { name: "c", pinned?: false },
          ],
        )
        expect(described_class.pinned_formulae).to eql(%w[a b])
      end
    end

    describe ".formula_installed_and_up_to_date?" do
      before do
        described_class.reset!
        allow_any_instance_of(Formula).to receive(:outdated?).and_return(true)
        allow(Formula).to receive(:installed_formula_names).and_return(%w[foo bar])
        allow(described_class).to receive_messages(outdated_formulae: %w[bar], formulae: [
          {
            name:         "foo",
            full_name:    "homebrew/tap/foo",
            aliases:      ["foobar"],
            args:         [],
            version:      "1.0",
            dependencies: [],
            requirements: [],
          },
          {
            name:         "bar",
            full_name:    "bar",
            aliases:      [],
            args:         [],
            version:      "1.0",
            dependencies: [],
            requirements: [],
          },
        ])
        stub_formula_loader formula("foo") {
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
        }
        stub_formula_loader formula("bar") {
          T.bind(self, T.class_of(Formula))
          url "bar-1.0"
        }
      end

      it "returns result" do
        expect(described_class.formula_installed_and_up_to_date?("foo")).to be(true)
        expect(described_class.formula_installed_and_up_to_date?("foobar")).to be(true)
        expect(described_class.formula_installed_and_up_to_date?("bar")).to be(false)
        expect(described_class.formula_installed_and_up_to_date?("baz")).to be(false)
      end
    end

    describe ".formula_installed_and_up_to_date? with an untrusted tap formula" do
      before do
        described_class.reset!
        allow(Homebrew::EnvConfig).to receive(:require_tap_trust?).and_return(true)
        allow(Formula).to receive(:installed_formula_names).and_return(["php@7.2"])
        allow(Homebrew::Trust).to receive(:trusted?).with(:formula, "shivammathur/php/php@7.2").and_return(false)
      end

      it "warns and marks the formula actionable without loading it" do
        expect(Formula).not_to receive(:installed)
        expect(Formula).not_to receive(:[])
        expect { expect(described_class.formula_installed_and_up_to_date?("shivammathur/php/php@7.2")).to be(false) }
          .to output(/Cannot check whether.*not trusted/).to_stderr
      end

      it "does not warn when upgrades are disabled" do
        expect(Formula).not_to receive(:installed)
        expect(Formula).not_to receive(:[])
        expect do
          expect(described_class.formula_installed_and_up_to_date?("shivammathur/php/php@7.2",
                                                                   no_upgrade: true)).to be(true)
        end
          .not_to output.to_stderr
      end

      it "detects missing formulae without loading the formula" do
        allow(Formula).to receive(:installed_formula_names).and_return([])

        expect(Formula).not_to receive(:installed)
        expect(Formula).not_to receive(:[])
        expect { expect(described_class.formula_installed_and_up_to_date?("shivammathur/php/php@7.2")).to be(false) }
          .not_to output.to_stderr
      end
    end

    context "when brew is installed" do
      context "when no formula is installed" do
        before do
          allow(described_class).to receive(:installed_formulae).and_return([])
          allow_any_instance_of(described_class).to receive(:conflicts_with).and_return([])
          allow_any_instance_of(described_class).to receive(:linked?).and_return(true)
        end

        it "install formula" do
          expect(Homebrew::Bundle).to receive(:system)
            .with(HOMEBREW_BREW_FILE, "install", "--formula", formula_name, "--with-option", verbose: false)
            .and_return(true)
          expect(installer.preinstall!).to be(true)
          expect(installer.install!).to be(true)
        end

        it "reports a failure" do
          expect(Homebrew::Bundle).to receive(:system)
            .with(HOMEBREW_BREW_FILE, "install", "--formula", formula_name, "--with-option", verbose: false)
            .and_return(false)
          expect(installer.preinstall!).to be(true)
          expect(installer.install!).to be(false)
        end

        it "installs and then pins the formula when the pin option is true" do
          allow(described_class).to receive(:pinned_formulae).and_return([])
          pinning = described_class.new(formula_name, options.merge(pin: true))
          expect(Homebrew::Bundle).to receive(:system)
            .with(HOMEBREW_BREW_FILE, "install", "--formula", formula_name, "--with-option", verbose: false)
            .and_return(true)
          expect(Homebrew::Bundle).to receive(:system)
            .with(HOMEBREW_BREW_FILE, "pin", "--formula", formula_name, verbose: false)
            .and_return(true)
          expect(pinning.preinstall!).to be(true)
          expect(pinning.install!).to be(true)
        end
      end

      context "when formula is installed" do
        before do
          allow_any_instance_of(described_class).to receive(:conflicts_with).and_return([])
          allow_any_instance_of(described_class).to receive(:linked?).and_return(true)
          allow_any_instance_of(Formula).to receive(:outdated?).and_return(true)
          allow(described_class).to receive_messages(installed_formulae: [formula_name],
                                                     outdated_formulae:  [formula_name])
        end

        it "upgrade formula" do
          expect(Homebrew::Bundle).to \
            receive(:system).with(HOMEBREW_BREW_FILE, "upgrade", "--formula", formula_name, verbose: false)
                            .and_return(true)
          expect(installer.preinstall!).to be(true)
          expect(installer.install!).to be(true)
        end

        it "reports a failure" do
          expect(Homebrew::Bundle).to \
            receive(:system).with(HOMEBREW_BREW_FILE, "upgrade", "--formula", formula_name, verbose: false)
                            .and_return(false)
          expect(installer.preinstall!).to be(true)
          expect(installer.install!).to be(false)
        end

        context "when formula pinned" do
          before do
            allow(described_class).to receive(:pinned_formulae).and_return([formula_name])
          end

          it "does not upgrade formula" do
            expect(Homebrew::Bundle).not_to \
              receive(:system).with(HOMEBREW_BREW_FILE, "upgrade", "--formula", formula_name, verbose: false)
            expect(installer.preinstall!).to be(false)
          end
        end

        context "when the pin option is true" do
          let(:options) { { args: ["with-option"], pin: true } }

          it "pins the formula instead of upgrading it" do
            allow(described_class).to receive(:pinned_formulae).and_return([])
            expect(Homebrew::Bundle).not_to \
              receive(:system).with(HOMEBREW_BREW_FILE, "upgrade", "--formula", formula_name, verbose: false)
            expect(Homebrew::Bundle).to \
              receive(:system).with(HOMEBREW_BREW_FILE, "pin", "--formula", formula_name, verbose: false)
                              .and_return(true)
            expect(described_class.install_verb(formula_name, options)).to eq("Pinning")
            expect(installer.preinstall!).to be(true)
            expect(installer.install!).to be(true)
          end

          it "skips a formula that is already pinned" do
            allow(described_class).to receive(:pinned_formulae).and_return([formula_name])
            expect(Homebrew::Bundle).not_to receive(:system)
            expect(installer.preinstall!).to be(false)
          end
        end

        context "when formula not upgraded" do
          before do
            allow(described_class).to receive(:outdated_formulae).and_return([])
          end

          it "does not upgrade formula" do
            expect(Homebrew::Bundle).not_to receive(:system)
            expect(installer.preinstall!).to be(false)
          end
        end
      end
    end

    describe "#changed?" do
      it "is false by default" do
        expect(described_class.new(formula_name).changed?).to be(false)
      end
    end

    describe "#start_service?" do
      it "is false by default" do
        expect(described_class.new(formula_name).start_service?).to be(false)
      end

      context "when the start_service option is true" do
        it "is true" do
          expect(described_class.new(formula_name, start_service: true).start_service?).to be(true)
        end
      end
    end

    describe "#start_service_needed?" do
      context "when a service is already started" do
        before do
          allow(Homebrew::Bundle::Brew::Services).to receive(:started?).with(formula_name).and_return(true)
        end

        specify do
          expect(described_class.new(formula_name).start_service_needed?).to be(false)
          expect(described_class.new(formula_name, start_service: true).start_service_needed?).to be(false)
          expect(described_class.new(formula_name, restart_service: true).start_service_needed?).to be(false)
          expect(described_class.new(formula_name,
                                     restart_service: :changed).start_service_needed?).to be(false)
          expect(described_class.new(formula_name,
                                     restart_service: :always).start_service_needed?).to be(false)
        end
      end

      context "when a service is not started" do
        before do
          allow(Homebrew::Bundle::Brew::Services).to receive(:started?).with(formula_name).and_return(false)
        end

        specify do
          expect(described_class.new(formula_name).start_service_needed?).to be(false)
          expect(described_class.new(formula_name, start_service: true).start_service_needed?).to be(true)
          expect(described_class.new(formula_name, restart_service: true).start_service_needed?).to be(true)
          expect(described_class.new(formula_name,
                                     restart_service: :changed).start_service_needed?).to be(true)
          expect(described_class.new(formula_name, restart_service: :always).start_service_needed?).to be(true)
        end
      end
    end

    describe "#restart_service?" do
      it "is false by default" do
        expect(described_class.new(formula_name).restart_service?).to be(false)
      end

      context "when the restart_service option is true" do
        it "is true" do
          expect(described_class.new(formula_name, restart_service: true).restart_service?).to be(true)
        end
      end

      context "when the restart_service option is always" do
        it "is true" do
          expect(described_class.new(formula_name, restart_service: :always).restart_service?).to be(true)
        end
      end

      context "when the restart_service option is changed" do
        it "is true" do
          expect(described_class.new(formula_name, restart_service: :changed).restart_service?).to be(true)
        end
      end
    end

    describe "#restart_service_needed?" do
      it "is false by default" do
        expect(described_class.new(formula_name).restart_service_needed?).to be(false)
      end

      context "when a service is unchanged" do
        before do
          allow_any_instance_of(described_class).to receive(:changed?).and_return(false)
        end

        specify do
          expect(described_class.new(formula_name, restart_service: true).restart_service_needed?).to be(false)
          expect(described_class.new(formula_name,
                                     restart_service: :always).restart_service_needed?).to be(true)
          expect(described_class.new(formula_name,
                                     restart_service: :changed).restart_service_needed?).to be(false)
        end
      end

      context "when a service is changed" do
        before do
          allow_any_instance_of(described_class).to receive(:changed?).and_return(true)
        end

        specify do
          expect(described_class.new(formula_name, restart_service: true).restart_service_needed?).to be(true)
          expect(described_class.new(formula_name,
                                     restart_service: :always).restart_service_needed?).to be(true)
          expect(described_class.new(formula_name,
                                     restart_service: :changed).restart_service_needed?).to be(true)
        end
      end
    end
  end

  describe Homebrew::Bundle::Brew::Topo do
    it "treats an edge to a missing node as a leaf" do
      topo = described_class.new
      topo["a"] = ["b"]
      topo["b"] = ["libice"]

      expect(topo.tsort).to eq(["libice", "b", "a"])
    end

    it "flattens a cyclic graph via strongly connected components without raising" do
      topo = described_class.new
      topo["a"] = ["b"]
      topo["b"] = ["a"]

      cycles = []
      expect(topo.tsort_with_cycles { |c| cycles.concat(c) }).to contain_exactly("a", "b")
      expect(cycles).to eq([["a", "b"]])
    end
  end
end
