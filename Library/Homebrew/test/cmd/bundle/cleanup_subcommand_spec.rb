# typed: true
# frozen_string_literal: true

require "bundle"
require "bundle/subcommand/cleanup"
require "trust"
require "utils"

RSpec.describe Homebrew::Cmd::Bundle::CleanupSubcommand do
  describe "#run" do
    it "asks before cleanup unless --force is passed" do
      args = args_for_subcommand(:cleanup, all?: false, formulae?: false, casks?: false, taps?: false, mas?: false,
                                           vscode?: false, cargo?: false, flatpak?: false, go?: false, krew?: false,
                                           npm?: false, uv?: false)
      context = bundle_subcommand_context(:cleanup)

      expect(described_class).to receive(:cleanup).with(hash_including(ask:   true,
                                                                       force: false))

      described_class.new(args, context:).run
    end

    it "does not ask before cleanup when --force is passed" do
      args = args_for_subcommand(:cleanup, all?: false, formulae?: false, casks?: false, taps?: false, mas?: false,
                                           vscode?: false, cargo?: false, flatpak?: false, go?: false, krew?: false,
                                           npm?: false, uv?: false)
      context = bundle_subcommand_context(:cleanup, force: true)

      expect(described_class).to receive(:cleanup).with(hash_including(ask:   false,
                                                                       force: true))

      described_class.new(args, context:).run
    end

    it "cleans up every supported type when --all is passed" do
      args = args_for_subcommand(:cleanup, all?: true, formulae?: false, casks?: false, taps?: false, mas?: false,
                                           vscode?: false, cargo?: false, flatpak?: false, go?: false, krew?: false,
                                           npm?: false, uv?: false)
      context = bundle_subcommand_context(:cleanup, no_type_args: false)

      expect(described_class).to receive(:cleanup).with(hash_including(
                                                          formulae: true, casks: true, taps: true,
                                                          extension_types: hash_including(
                                                            cargo:   true,
                                                            flatpak: true,
                                                            go:      true,
                                                            krew:    true,
                                                            mas:     true,
                                                            npm:     true,
                                                            uv:      true,
                                                            vscode:  true,
                                                          )
                                                        ))

      described_class.new(args, context:).run
    end

    it "does not clean up disabled types by default" do
      args = args_for_subcommand(:cleanup, no_formulae?: true, no_mas?: true)
      context = bundle_subcommand_context(:cleanup)

      expect(described_class).to receive(:cleanup).with(hash_including(
                                                          formulae: false, casks: true, taps: true,
                                                          extension_types: hash_including(mas: false, vscode: true)
                                                        ))

      described_class.new(args, context:).run
    end

    it "treats --no-tap as --no-cleanup-tap" do
      args = args_for_subcommand(:cleanup, no_taps?: true)
      context = bundle_subcommand_context(:cleanup)

      expect(described_class).to receive(:cleanup).with(hash_including(taps: false))

      described_class.new(args, context:).run
    end

    it "does not clean up types disabled by environment" do
      args = args_for_subcommand(:cleanup, no_cleanup_brew?: true, no_cleanup_mas?: true)
      context = bundle_subcommand_context(:cleanup)

      expect(described_class).to receive(:cleanup).with(hash_including(
                                                          formulae: false, casks: true, taps: true,
                                                          extension_types: hash_including(mas: false, vscode: true)
                                                        ))

      described_class.new(args, context:).run
    end
  end

  describe "read Brewfile and current installation", :no_api do
    let(:brewfile_entries) { described_class.dsl&.entries || raise("Brewfile DSL is unset") }

    before do
      described_class.reset!

      # don't try to load gcc/glibc
      allow(DevelopmentTools).to receive_messages(needs_libc_formula?: false, needs_compiler_formula?: false)

      allow_any_instance_of(Pathname).to receive(:read).and_return <<~RUBY
        tap 'x'
        tap 'y'
        cask '123'
        brew 'a'
        brew 'b'
        brew 'd2'
        brew 'homebrew/tap/f'
        brew 'homebrew/tap/g'
        brew 'homebrew/tap/h'
        brew 'homebrew/tap/i2'
        brew 'homebrew/tap/hasdependency'
        brew 'hasbuilddependency1'
        brew 'hasbuilddependency2'
        brew 'hasbuilddependency3'
        mas 'appstoreapp1', id: 1
        vscode 'VsCodeExtension1'
      RUBY
      described_class.read_dsl_from_brewfile!
      %w[a b d2 homebrew/tap/f homebrew/tap/g homebrew/tap/h homebrew/tap/i2
         homebrew/tap/hasdependency hasbuilddependency1 hasbuilddependency2
         hasbuilddependency3].each do |full_name|
        tap_name = Utils.tap_from_full_name(full_name)
        name = Utils.name_from_full_name(full_name)
        tap = (Tap.fetch(tap_name) if tap_name.present?)
        f = formula(name, tap:) do
          T.bind(self, T.class_of(Formula))
          url "#{name}-1.0"
        end
        stub_formula_loader f, full_name
      end
    end

    it "computes which casks to uninstall" do
      allow(Homebrew::Bundle::Cask).to receive(:casks).and_return([Cask::Cask.new("123"), Cask::Cask.new("456")])
      expect(described_class.casks_to_uninstall).to eql(%w[456])
    end

    describe ".casks_to_uninstall" do
      test_each(%w[dependency user/apps/dependency User/Apps/dependency user/apps/old-dependency]) do |ref|
        it "keeps the installed dependency and its dependencies for #{ref}" do
          app = Cask::Cask.new("123") { depends_on cask: [ref, "other/tap/456"] }
          dependency = Cask::Cask.new("dependency", tap: Tap.fetch("user/apps")) { depends_on cask: "nested" }
          allow(dependency).to receive(:old_tokens).and_return(["old-dependency"])
          allow(Homebrew::Bundle::Cask).to receive(:casks).and_return([
            app, dependency, Cask::Cask.new("nested"), Cask::Cask.new("456", tap: Tap.fetch("user/apps"))
          ])

          expect(described_class.casks_to_uninstall).to eql(%w[456])
        end
      end

      it "keeps an installed third-party cask listed by its old token" do
        renamed = Cask::Cask.new("renamed", tap: Tap.fetch("user/apps"))
        allow(renamed).to receive(:old_tokens).and_return(["123"])
        allow(Homebrew::Bundle::Cask).to receive(:casks).and_return([renamed])

        expect(described_class.casks_to_uninstall).to be_empty
      end
    end

    context "with installed formulae from multiple taps and a cask dependency" do
      before do
        dependencies_arrays_hash = { dependencies: [] }
        build_dependencies = { "hasbuilddependency1" => "builddependency1",
                               "hasbuilddependency2" => "builddependency2",
                               "hasbuilddependency3" => "builddependency3" }
        formulae_hash = [
          { name: "a2", full_name: "a2", aliases: ["a"], dependencies: ["d"] },
          { name: "c", full_name: "c" },
          { name: "d", full_name: "homebrew/tap/d", aliases: ["d2"] },
          { name: "e", full_name: "homebrew/tap/e" },
          { name: "f", full_name: "homebrew/tap/f" },
          { name: "h", full_name: "other/tap/h" },
          { name: "i", full_name: "homebrew/tap/i", aliases: ["i2"] },
          { name: "hasdependency", full_name: "homebrew/tap/hasdependency", dependencies: ["isdependency"] },
          { name: "isdependency", full_name: "homebrew/tap/isdependency" },
          { name: "hasbuilddependency1", full_name: "hasbuilddependency1" },
          { name: "hasbuilddependency2", full_name: "hasbuilddependency2" },
          { name: "hasbuilddependency3", full_name: "hasbuilddependency3" },
          { name: "builddependency1", full_name: "builddependency1" },
          { name: "builddependency2", full_name: "builddependency2" },
          { name: "builddependency3", full_name: "builddependency3" },
          { name: "caskdependency", full_name: "homebrew/tap/caskdependency" },
          { name: "pinned", full_name: "pinned" },
        ].map { |formula| dependencies_arrays_hash.merge(formula) }
        allow(Homebrew::Bundle::Brew).to receive(:formulae).and_return(formulae_hash)

        built_from_source = %w[hasbuilddependency2 builddependency3]
        formulae_hash.each do |hash_formula|
          name = hash_formula[:name]
          full_name = hash_formula[:full_name]
          tap = Tap.fetch(Utils.tap_from_full_name(full_name) || "homebrew/core")
          f = formula(name, tap:) do
            T.bind(self, T.class_of(Formula))
            url "#{name}-1.0"
            depends_on build_dependencies.fetch(name) => :build if build_dependencies.key?(name)
          end
          stub_formula_loader f, full_name
          # A build dependency stays for a formula built from source or when it was built from source itself.
          tab = instance_double(Tab, poured_from_bottle: built_from_source.exclude?(name))
          allow(f).to receive_messages(installed_runtime_dependency_names: hash_formula[:dependencies],
                                       any_installed_keg: instance_double(Keg, tab:),
                                       bottled?: true, pour_bottle?: true, pinned?: name == "pinned")
        end

        allow(Homebrew::Bundle::Cask).to receive(:formula_dependencies).and_return(%w[caskdependency])
      end

      it "computes which formulae to uninstall" do
        expect(described_class.formulae_to_uninstall).to eql %w[
          c
          homebrew/tap/e
          other/tap/h
          builddependency1
          pinned
        ]
      end
    end

    it "computes which tap to untap" do
      allow(Homebrew::Bundle::Tap).to \
        receive(:tap_names).and_return(%w[z homebrew/core homebrew/tap])
      expect(described_class.taps_to_untap).to eql(%w[z])
    end

    describe ".taps_to_untap" do
      before do
        allow_any_instance_of(Pathname).to receive(:read).and_return <<~RUBY
          brew "homebrew/tap/foo"
        RUBY
        described_class.read_dsl_from_brewfile!

        allow(Homebrew::Bundle::Brew).to receive(:formulae).and_return([
          { name: "foo", full_name: "homebrew/tap/foo", dependencies: [] },
        ])
        stub_formula_loader formula("foo", tap: Tap.fetch("homebrew/tap")) {
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
        }, "homebrew/tap/foo"
      end

      it "keeps taps referenced by fully qualified formulae" do
        allow(Homebrew::Bundle::Tap).to \
          receive(:tap_names).and_return(%w[homebrew/core homebrew/tap])

        expect([described_class.formulae_to_uninstall, described_class.taps_to_untap]).to all(be_empty)
      end
    end

    context "with fully qualified casks" do
      before do
        allow_any_instance_of(Pathname).to receive(:read).and_return <<~RUBY
          cask "homebrew/tap/foo"
        RUBY
        described_class.read_dsl_from_brewfile!

        allow(Homebrew::Bundle::Cask).to receive(:casks).and_return([
          Cask::Cask.new("foo", tap: Tap.fetch("homebrew/tap")),
        ])
        allow(Homebrew::Bundle::Brew).to receive(:formulae).and_return([])
      end

      it "keeps their taps" do
        allow(Homebrew::Bundle::Tap).to \
          receive(:tap_names).and_return(%w[homebrew/core homebrew/tap])

        expect([described_class.casks_to_uninstall, described_class.taps_to_untap]).to all(be_empty)
      end

      it "keeps the qualified renamed cask when another tap owns the old token" do
        requested = Cask::Cask.new("new-foo", tap: Tap.fetch("homebrew/tap"))
        allow(requested).to receive(:old_tokens).and_return(["foo"])
        collision = Cask::Cask.new("foo", tap: Tap.fetch("other/tap"))
        allow(Homebrew::Bundle::Cask).to receive(:casks).and_return([requested, collision])

        expect(described_class.casks_to_uninstall).to eq(["foo"])
      end
    end

    context "with a cask dependency from another tap" do
      before do
        described_class.read_dsl_from_brewfile!(dsl: Homebrew::Bundle::Dsl.new(StringIO.new('cask "user/apps/app"')))
        app = Cask::Cask.new("app", tap: Tap.fetch("user/apps")) { depends_on cask: "other/tools/helper" }
        helper = Cask::Cask.new("helper", tap: Tap.fetch("other/tools"))
        allow(Homebrew::Bundle::Cask).to receive(:casks).and_return([app, helper])
        allow(Homebrew::Bundle::Brew).to receive(:formulae).and_return([])
        allow(Homebrew::Bundle::Tap).to receive(:tap_names).and_return(%w[user/apps other/tools])
      end

      it "keeps the dependency's tap even when the Brewfile does not name it" do
        expect(described_class.taps_to_untap).to be_empty
      end
    end

    context "when computing which taps to keep" do
      before do
        allow_any_instance_of(Pathname).to receive(:read).and_return <<~RUBY
          brew "foo"
        RUBY
        described_class.read_dsl_from_brewfile!

        allow(Homebrew::Bundle::Tap).to \
          receive(:tap_names).and_return(%w[z homebrew/core homebrew/tap])
      end

      it "ignores unavailable formulae" do
        allow(Formulary).to \
          receive(:factory).and_raise(TapFormulaUnavailableError.new(Tap.fetch("homebrew/tap"), "foo"))
        expect(described_class.taps_to_untap).to eql(%w[z homebrew/tap])
      end

      it "ignores formulae deleted from homebrew/core" do
        allow(Formulary).to receive(:factory).and_raise(FormulaUnavailableError.new("foo"))
        expect(described_class.taps_to_untap).to eql(%w[z homebrew/tap])
      end
    end

    context "when computing which formulae to uninstall" do
      before do
        name = full_name ="c"
        allow(Homebrew::Bundle::Brew).to receive(:formulae).and_return([{ name:, full_name: }])
        f = formula(name) do
          T.bind(self, T.class_of(Formula))
          url "#{name}-1.0"
        end
        stub_formula_loader f, name
        f.rack.mkpath

        keg = instance_double(Keg)
        allow(keg).to receive(:keepme_refs).and_return(["/some/file"])
        allow(f).to receive(:installed_kegs).and_return([keg])
      end

      it "ignores formulae with .keepme references" do
        expect(described_class.formulae_to_uninstall).to be_empty
      end
    end

    context "with .keepme references" do
      before do
        formulae = %w[c dependency].map do |name|
          f = formula(name) do
            T.bind(self, T.class_of(Formula))
            url "#{name}-1.0"
          end
          stub_formula_loader f, name
          f
        end
        allow(Homebrew::Bundle::Brew).to receive(:formulae)
          .and_return(formulae.map { |f| { name: f.name, full_name: f.full_name } })
        keg = instance_double(Keg, keepme_refs: ["/some/file"])
        formulae.fetch(0).rack.mkpath
        allow(formulae.fetch(0)).to receive_messages(installed_kegs:                     [keg],
                                                     installed_runtime_dependency_names: ["dependency"])
      end

      it "keeps the dependencies of formulae" do
        expect(described_class.formulae_to_uninstall).to be_empty
      end
    end

    it "keeps unpack dependencies only for casks that stay installed" do
      kept = Cask::Cask.new("123")
      removed = Cask::Cask.new("456") { url "https://example.org/removed.7z" }
      allow(kept).to receive(:tab).and_return(Cask::Tab.new(unpack_dependencies: ["unzip"]))
      allow(Homebrew::Bundle::Cask).to receive(:casks).and_return([kept, removed])
      formulae = %w[unzip p7zip].map do |name|
        stub_formula_loader formula(name, url: "#{name}-1.0"), name
        { name:, full_name: name }
      end
      allow(Homebrew::Bundle::Brew).to receive(:formulae).and_return(formulae)

      expect(described_class.formulae_to_uninstall).to eq(["p7zip"])
    end

    context "when a cask depends on a formula outside the Brewfile" do
      before do
        allow(Homebrew::Bundle::Cask).to receive(:casks).and_return([
          Cask::Cask.new("123"), Cask::Cask.new("456") { depends_on formula: "caskdependency" }
        ])
        allow(Homebrew::Bundle::Brew).to receive(:formulae)
          .and_return([{ name: "caskdependency", full_name: "caskdependency" }])
        stub_formula_loader formula("caskdependency") {
          T.bind(self, T.class_of(Formula))
          url "caskdependency-1.0"
        }, "caskdependency"
      end

      it "uninstalls the formula along with the cask" do
        expect(described_class.formulae_to_uninstall).to eql(%w[caskdependency])
      end

      it "keeps the formula when casks are not cleaned up" do
        allow(described_class).to receive(:system_output_no_stderr).and_return("")
        expect(Kernel).not_to receive(:system)
        extension_types = Homebrew::Bundle.extensions.to_h { |extension| [extension.type, false] }
        described_class.cleanup(force: true, casks: false, taps: false, extension_types:)
      end

      it "keeps the formula of a Brewfile cask that is not installed" do
        allow(Homebrew::Bundle::Cask).to receive(:casks).and_return([])
        allow(Cask::CaskLoader).to receive(:load).with("123")
                                                 .and_return(Cask::Cask.new("123") {
                                                               depends_on formula: "caskdependency"
                                                             })
        allow(described_class).to receive(:system_output_no_stderr).and_return("")
        expect(Kernel).not_to receive(:system)
        extension_types = Homebrew::Bundle.extensions.to_h { |extension| [extension.type, false] }
        described_class.cleanup(force: true, casks: false, taps: false, extension_types:)
      end
    end

    context "with a formula installed from HEAD" do
      before do
        allow(Homebrew::Bundle::Brew).to receive(:formulae).and_return([
          { name: "g", full_name: "homebrew/tap/g" },
          { name: "headdependency", full_name: "headdependency" },
        ])
        head_formula = formula("g", tap: Tap.fetch("homebrew/tap")) do
          T.bind(self, T.class_of(Formula))
          url "g-1.0"
          head do
            url "https://github.com/Homebrew/g.git"
            depends_on "headdependency" => :build
          end
        end
        stub_formula_loader head_formula, "homebrew/tap/g"
        stub_formula_loader formula("headdependency") {
          T.bind(self, T.class_of(Formula))
          url "headdependency-1.0"
        }, "headdependency"
        tab = Tab.empty
        tab.tabfile = (head_formula.rack/"HEAD-1234567").tap(&:mkpath)/AbstractTab::FILENAME
        tab.source["spec"] = "head"
        tab.write
      end

      it "keeps the build dependencies of formulae installed from HEAD" do
        expect(described_class.formulae_to_uninstall).to be_empty
      end
    end

    context "with an installed package manager of Brewfile extensions" do
      before do
        names = %w[mas uv]
        installed = names.map { |name| { name:, full_name: name } }
        allow(Homebrew::Bundle::Brew).to receive(:formulae).and_return(installed)
        names.each do |name|
          stub_formula_loader formula(name) {
            T.bind(self, T.class_of(Formula))
            url "#{name}-1.0"
          }, name
        end
      end

      it "keeps only the package manager of an extension with Brewfile entries" do
        expect(described_class.formulae_to_uninstall).to eql(%w[uv])
      end
    end

    describe ".formulae_to_uninstall" do
      before do
        allow(Homebrew::Bundle::Brew).to receive(:formulae)
          .and_return([{ name: "deleted", full_name: "homebrew/tap/deleted" }])
        allow(Formulary).to receive(:loader_for).with(/deleted/, any_args).and_call_original
        keg_path = HOMEBREW_CELLAR/"deleted/1.0"
        (keg_path/".brew").mkpath
        (keg_path/".brew/deleted.rb").write <<~RUBY
          class Deleted < Formula
            url "deleted-1.0"
          end
        RUBY
        tab = Tab.empty
        tab.tabfile = keg_path/AbstractTab::FILENAME
        tab.source["tap"] = "homebrew/tap"
        tab.write
      end

      it "uninstalls a formula that was deleted from its tap" do
        expect(described_class.formulae_to_uninstall).to eql(%w[homebrew/tap/deleted])
      end
    end

    it "computes which VSCode extensions to uninstall" do
      allow(Homebrew::Bundle::VscodeExtension).to receive(:extensions).and_return(%w[z])
      expect(Homebrew::Bundle::VscodeExtension.cleanup_items(brewfile_entries)).to eql(%w[z])
    end

    it "computes which VSCode extensions to uninstall irrespective of case of the extension name" do
      allow(Homebrew::Bundle::VscodeExtension).to receive(:extensions).and_return(%w[z vscodeextension1])
      expect(Homebrew::Bundle::VscodeExtension.cleanup_items(brewfile_entries)).to eql(%w[z])
    end

    it "computes which flatpaks to uninstall" do
      allow_any_instance_of(Pathname).to receive(:read).and_return <<~RUBY
        flatpak 'org.gnome.Calculator'
      RUBY
      described_class.read_dsl_from_brewfile!
      allow(Homebrew::Bundle::Flatpak).to receive_messages(
        package_manager_installed?: true,
        packages:                   %w[org.gnome.Calculator org.mozilla.firefox],
      )
      expect(Homebrew::Bundle::Flatpak.cleanup_items(brewfile_entries)).to eql(%w[org.mozilla.firefox])
    end
  end

  context "when Brewfile formulae are installed as dependencies", :no_api do
    let(:dsl) { Homebrew::Bundle::Dsl.new(StringIO.new("brew 'testball'")) }
    let(:tabfile) { mktmpdir/AbstractTab::FILENAME }

    before do
      described_class.reset!
      tab = Tab.empty
      tab.tabfile = tabfile
      tab.installed_on_request = false
      tab.write
      allow(Formula).to receive(:installed_formula_names).and_return(["testball"])
      allow(Tab).to receive(:for_name).with("testball") { Tab.from_file(tabfile) }
      allow(described_class).to receive_messages(casks_to_uninstall: [], formulae_to_uninstall: [], taps_to_untap: [])
      Homebrew::Bundle.extensions.select(&:cleanup_supported?).each do |extension|
        allow(extension).to receive(:cleanup_items).and_return([])
      end
      allow(described_class).to receive(:system_output_no_stderr).and_return("")
    end

    it "protects Brewfile formulae before uninstalling a cask", :aggregate_failures do
      allow(described_class).to receive(:casks_to_uninstall).and_return(["example-app"])
      expect(Kernel).to receive(:system).with(HOMEBREW_BREW_FILE, "uninstall", "--cask", "--force", "example-app") do
        expect(Tab.from_file(tabfile).installed_on_request).to be(true)
      end

      described_class.cleanup(force: true, dsl:)
    end

    it "protects Brewfile formulae before cleanup when nothing is uninstalled", :aggregate_failures do
      expect(described_class).to receive(:system_output_no_stderr).with(HOMEBREW_BREW_FILE, "cleanup") do
        expect(Tab.from_file(tabfile).installed_on_request).to be(true)
        ""
      end

      described_class.cleanup(force: true, dsl:)
    end

    it "does not change receipts without force" do
      allow(Homebrew::Cleanup).to receive(:dry_run_output).with(quiet: true).and_return("")
      contents = tabfile.read

      described_class.cleanup(dsl:)

      expect(tabfile.read).to eq(contents)
    end
  end

  context "when there are no formulae to uninstall and no taps to untap" do
    before do
      described_class.reset!
      allow_any_instance_of(Pathname).to receive(:read).and_return("")
      allow(described_class).to receive_messages(casks_to_uninstall: [],
                                                 formulae_to_uninstall: [], taps_to_untap: [])
      allow(Homebrew::Bundle::VscodeExtension).to receive(:cleanup_items).and_return([])
      allow(Homebrew::Bundle::Flatpak).to receive(:cleanup_items).and_return([])
    end

    it "does nothing", :aggregate_failures do
      expect(Kernel).not_to receive(:system)
      expect(described_class).to receive(:system_output_no_stderr).and_return("")
      described_class.cleanup(force: true)
    end
  end

  context "when there are trusted Brewfile entries", :trust_store do
    let(:dsl) do
      Homebrew::Bundle::Dsl.new(StringIO.new(<<~RUBY))
        tap "trusted/tap", trusted: true
        tap "thirdparty/tap", trusted: {
          formula: "foo",
          casks: ["bar"],
          command: "baz",
        }
        brew "thirdparty/tap/qux", trusted: true
        cask "thirdparty/tap/quux", trusted: true
      RUBY
    end

    before do
      described_class.reset!
      allow(described_class).to receive_messages(casks_to_uninstall: [],
                                                 formulae_to_uninstall: [], taps_to_untap: [])
      allow(Homebrew::Bundle::VscodeExtension).to receive(:cleanup_items).and_return([])
      allow(Homebrew::Bundle::Flatpak).to receive(:cleanup_items).and_return([])
      allow(described_class).to receive(:system_output_no_stderr).and_return("")

      Homebrew::Trust.trust!(:tap, "old/tap")
      Homebrew::Trust.trust!(:formula, "old/tap/foo")
      Homebrew::Trust.trust!(:cask, "old/tap/bar")
      Homebrew::Trust.trust!(:command, "old/tap/baz")
    end

    it "lists trust changes alongside other cleanup" do
      allow(Homebrew::Cleanup).to receive(:dry_run_output).and_return("cleaned")

      expect { described_class.cleanup(dsl:) }.to output(<<~EOS).to_stdout
        Would `brew cleanup`:
        cleaned
        Would untrust taps:
        old/tap
        Would untrust formulae:
        old/tap/foo
        Would untrust casks:
        old/tap/bar
        Would untrust commands:
        old/tap/baz
        Would trust taps:
        trusted/tap
        Would trust formulae:
        thirdparty/tap/foo
        thirdparty/tap/qux
        Would trust casks:
        thirdparty/tap/bar
        thirdparty/tap/quux
        Would trust commands:
        thirdparty/tap/baz
        Run `brew bundle cleanup --force` with the same options to make these changes.
      EOS
    end

    it "does not ask when only trust would change" do
      allow(Homebrew::Cleanup).to receive(:dry_run_output).and_return("")
      expect(Homebrew::Ask).not_to receive(:confirm?)

      described_class.cleanup(dsl:, ask: true)
    end

    it "resets the trust store to the Brewfile entries on forced cleanup", :aggregate_failures do
      described_class.cleanup(force: true, dsl:)

      expect(Homebrew::Trust.trusted_entries(:tap)).to eq(["trusted/tap"])
      expect(Homebrew::Trust.trusted_entries(:formula)).to eq(%w[thirdparty/tap/foo thirdparty/tap/qux])
      expect(Homebrew::Trust.trusted_entries(:cask)).to eq(%w[thirdparty/tap/bar thirdparty/tap/quux])
      expect(Homebrew::Trust.trusted_entries(:command)).to eq(["thirdparty/tap/baz"])
    end
  end

  context "when there are casks to uninstall" do
    before do
      described_class.reset!
      allow_any_instance_of(Pathname).to receive(:read).and_return("")
      allow(described_class).to receive_messages(casks_to_uninstall: %w[a b], formulae_to_uninstall: [],
                                                 taps_to_untap: [])
      allow(Homebrew::Bundle::VscodeExtension).to receive(:cleanup_items).and_return([])
      allow(Homebrew::Bundle::Flatpak).to receive(:cleanup_items).and_return([])
    end

    it "uninstalls casks", :aggregate_failures do
      expect(Kernel).to receive(:system).with(HOMEBREW_BREW_FILE, "uninstall", "--cask", "--force", "a",
                                              "b").and_return(true)
      expect(described_class).to receive(:system_output_no_stderr).and_return("")
      expect { described_class.cleanup(force: true) }.to output(/Uninstalled 2 casks/).to_stdout
    end

    it "does not uninstall casks if --formulae is disabled", :aggregate_failures do
      expect(Kernel).not_to receive(:system)
      expect(described_class).to receive(:system_output_no_stderr).and_return("")
      expect { described_class.cleanup(force: true, casks: false) }.not_to output.to_stdout
    end
  end

  context "when there are casks to zap" do
    before do
      described_class.reset!
      allow_any_instance_of(Pathname).to receive(:read).and_return("")
      allow(described_class).to receive_messages(casks_to_uninstall: %w[a b], formulae_to_uninstall: [],
                                                 taps_to_untap: [])
      allow(Homebrew::Bundle::VscodeExtension).to receive(:cleanup_items).and_return([])
      allow(Homebrew::Bundle::Flatpak).to receive(:cleanup_items).and_return([])
    end

    it "uninstalls casks", :aggregate_failures do
      expect(Kernel).to receive(:system).with(HOMEBREW_BREW_FILE, "uninstall", "--cask", "--zap", "--force", "a",
                                              "b").and_return(true)
      expect(described_class).to receive(:system_output_no_stderr).and_return("")
      expect { described_class.cleanup(force: true, zap: true) }.to output(/Uninstalled 2 casks/).to_stdout
    end

    it "does not uninstall casks if --casks is disabled", :aggregate_failures do
      expect(Kernel).not_to receive(:system)
      expect(described_class).to receive(:system_output_no_stderr).and_return("")
      expect do
        described_class.cleanup(force: true, zap: true, casks: false)
      end.not_to output.to_stdout
    end
  end

  context "when there are formulae to uninstall" do
    before do
      described_class.reset!
      allow(described_class).to receive_messages(casks_to_uninstall: [], formulae_to_uninstall: %w[a b],
                                                 taps_to_untap: [])
      allow(Homebrew::Bundle::VscodeExtension).to receive(:cleanup_items).and_return([])
      allow(Homebrew::Bundle::Flatpak).to receive(:cleanup_items).and_return([])
      allow(Homebrew::Bundle).to receive(:mark_as_installed_on_request!)
      allow_any_instance_of(Pathname).to receive(:read).and_return("")
    end

    it "uninstalls formulae", :aggregate_failures do
      expect(Kernel).to receive(:system).with(HOMEBREW_BREW_FILE, "uninstall", "--formula", "--force", "a",
                                              "b").and_return(true)
      expect(described_class).to receive(:system_output_no_stderr).and_return("")
      expect { described_class.cleanup(force: true) }.to output(/Uninstalled 2 formulae/).to_stdout
    end

    it "does not uninstall formulae if --casks is disabled", :aggregate_failures do
      expect(Kernel).not_to receive(:system)
      expect(described_class).to receive(:system_output_no_stderr).and_return("")
      expect do
        described_class.cleanup(force: true, formulae: false)
      end.not_to output.to_stdout
    end
  end

  context "when there are taps to untap" do
    before do
      described_class.reset!
      allow_any_instance_of(Pathname).to receive(:read).and_return("")
      allow(described_class).to receive_messages(casks_to_uninstall: [], formulae_to_uninstall: [],
                                                 taps_to_untap: %w[a b])
      allow(Homebrew::Bundle::VscodeExtension).to receive(:cleanup_items).and_return([])
      allow(Homebrew::Bundle::Flatpak).to receive(:cleanup_items).and_return([])
    end

    it "untaps taps", :aggregate_failures do
      expect(Kernel).to receive(:system).with(HOMEBREW_BREW_FILE, "untap", "a", "b").and_return(true)
      expect(described_class).to receive(:system_output_no_stderr).and_return("")
      described_class.cleanup(force: true)
    end

    it "does not untap taps if --taps is disabled", :aggregate_failures do
      expect(Kernel).not_to receive(:system)
      expect(described_class).to receive(:system_output_no_stderr).and_return("")
      described_class.cleanup(force: true, taps: false)
    end
  end

  context "when there are VSCode extensions to uninstall" do
    before do
      described_class.reset!
      allow_any_instance_of(Pathname).to receive(:read).and_return("")
      allow(described_class).to receive_messages(casks_to_uninstall: [],
                                                 formulae_to_uninstall: [], taps_to_untap: [])
      allow(Homebrew::Bundle::VscodeExtension).to receive_messages(package_manager_executable: Pathname("code"),
                                                                   cleanup_items:              %w[GitHub.codespaces])
      allow(Homebrew::Bundle::Flatpak).to receive(:cleanup_items).and_return([])
    end

    it "uninstalls extensions", :aggregate_failures do
      expect(Kernel).to receive(:system).with("code", "--uninstall-extension", "GitHub.codespaces").and_return(true)
      expect(described_class).to receive(:system_output_no_stderr).and_return("")
      described_class.cleanup(force: true)
    end

    it "does not uninstall extensions if --vscode is disabled", :aggregate_failures do
      expect(Kernel).not_to receive(:system)
      expect(described_class).to receive(:system_output_no_stderr).and_return("")
      described_class.cleanup(force: true, extension_types: { vscode: false })
    end
  end

  context "when there are flatpaks to uninstall" do
    before do
      described_class.reset!
      allow_any_instance_of(Pathname).to receive(:read).and_return("")
      allow(described_class).to receive_messages(casks_to_uninstall: [],
                                                 formulae_to_uninstall: [], taps_to_untap: [])
      allow(Homebrew::Bundle::VscodeExtension).to receive(:cleanup_items).and_return([])
      allow(Homebrew::Bundle::Flatpak).to receive_messages(cleanup_items:              %w[org.gnome.Calculator],
                                                           package_manager_executable: Pathname("flatpak"))
    end

    it "uninstalls flatpaks", :aggregate_failures do
      expect(Kernel).to receive(:system).with("flatpak", "uninstall", "-y", "--system",
                                              "org.gnome.Calculator").and_return(true)
      expect(described_class).to receive(:system_output_no_stderr).and_return("")
      expect { described_class.cleanup(force: true) }.to output(/Uninstalled 1 flatpak/).to_stdout
    end

    it "does not uninstall flatpaks if --flatpak is disabled", :aggregate_failures do
      expect(Kernel).not_to receive(:system)
      expect(described_class).to receive(:system_output_no_stderr).and_return("")
      described_class.cleanup(force: true, extension_types: { flatpak: false })
    end
  end

  context "when there are casks and formulae to uninstall and taps to untap but without passing `--force`" do
    before do
      described_class.reset!
      allow_any_instance_of(Pathname).to receive(:read).and_return("")
      allow(described_class).to receive_messages(casks_to_uninstall:    %w[a b],
                                                 formulae_to_uninstall: %w[
                                                   a b
                                                 ],
                                                 taps_to_untap:         %w[
                                                   a b
                                                 ])
      allow(Homebrew::Bundle::VscodeExtension).to receive(:cleanup_items).and_return(%w[a b])
      allow(Homebrew::Bundle::Flatpak).to receive(:cleanup_items).and_return(%w[a b])
    end

    let(:output_pattern) do
      Regexp.new(
        "Would uninstall casks:.*Would uninstall formulae:.*Would untap:.*" \
        "Would uninstall VSCode extensions:.*Would uninstall flatpaks:",
        Regexp::MULTILINE,
      )
    end

    it "lists casks, formulae and taps", :aggregate_failures do
      expect(Formatter).to receive(:columns).with(%w[a b]).exactly(5).times.and_return("a b")
      expect(Kernel).not_to receive(:system)
      expect(Homebrew::Cleanup).to receive(:dry_run_output).with(quiet: true).and_return("")
      expect { described_class.cleanup }.to raise_error(SystemExit).and output(output_pattern).to_stdout
    end

    context "with confirmation enabled" do
      before do
        allow(Homebrew::Ask).to receive(:confirm?).with(action: "cleanup").and_return(true)
        allow(Homebrew::Bundle).to receive(:mark_as_installed_on_request!)
        allow(Kernel).to receive(:system).and_return(true)
        allow(described_class).to receive(:system_output_no_stderr).and_return("")
        allow(Formatter).to receive(:columns).with(%w[a b]).and_return("a b")
      end

      it "cleans up without suggesting --force", :aggregate_failures do
        [["uninstall", "--cask", "--force"], ["uninstall", "--formula", "--force"], ["untap"]].each do |args|
          expect(Kernel).to receive(:system).with(HOMEBREW_BREW_FILE, *args, "a", "b").and_return(true)
        end
        expect(Homebrew::Cleanup).to receive(:dry_run_output).with(quiet: true).and_return("")
        expect { described_class.cleanup(ask: true) }.not_to output(/Run .brew bundle cleanup --force/).to_stdout
      end
    end
  end

  context "when there is brew cleanup output" do
    before do
      described_class.reset!
      allow_any_instance_of(Pathname).to receive(:read).and_return("")
      allow(described_class).to receive_messages(casks_to_uninstall: [],
                                                 formulae_to_uninstall: [], taps_to_untap: [])
      allow(Homebrew::Bundle::VscodeExtension).to receive(:cleanup_items).and_return([])
      allow(Homebrew::Bundle::Flatpak).to receive(:cleanup_items).and_return([])
    end

    def sane?
      expect(described_class).not_to receive(:system_output_no_stderr)
      expect(Homebrew::Cleanup).to receive(:dry_run_output).with(quiet: true).and_return("cleaned")
    end

    context "with --force" do
      it "prints output", :aggregate_failures do
        expect(described_class).to receive(:system_output_no_stderr).and_return("cleaned")
        expect { described_class.cleanup(force: true) }.to output(/cleaned/).to_stdout
      end
    end

    context "without --force" do
      it "prints output" do
        sane?
        expect { described_class.cleanup }.to output(<<~EOS).to_stdout
          Would `brew cleanup`:
          cleaned
          Run `brew bundle cleanup --force` with the same options to make these changes.
        EOS
      end
    end
  end

  describe "cleanup failure reporting" do
    before do
      described_class.reset!
      Homebrew::Bundle.extensions.each do |extension|
        allow(extension).to receive(:cleanup_items).and_return([])
      end
      Homebrew.failed = false
      allow(Homebrew::Trust).to receive(:replace!)
      allow(Homebrew::Bundle).to receive(:mark_as_installed_on_request!)
      allow(Homebrew::Bundle::Npm).to receive(:cleanup_items).and_return(["remaining"])
      allow(Homebrew::Bundle::Npm).to receive(:cleanup!)
      allow(described_class).to receive_messages(casks_to_uninstall:      %w[first second],
                                                 formulae_to_uninstall:   %w[first second],
                                                 taps_to_untap:           %w[first/tap second/tap],
                                                 system_output_no_stderr: "")
      allow(Kernel).to receive(:system).and_return(true)
    end

    let(:dsl) { Homebrew::Bundle::Dsl.new(StringIO.new("")) }

    let(:uninstall_args) { %w[uninstall --formula --force first second] }

    def expect_final_cleanup
      expect(described_class).to receive(:system_output_no_stderr).with(HOMEBREW_BREW_FILE,
                                                                        "cleanup").ordered.and_return("")
    end

    def expect_cleanup_failure(message, **options)
      expect { described_class.cleanup(force: true, dsl:, **options) }.to(
        change(Homebrew, :failed?).from(false).to(true).and(output(message).to_stderr),
      )
    end

    test_each([
      [["uninstall", "--cask", "--force", "first", "second"], "Failed to uninstall casks"],
      [["uninstall", "--cask", "--zap", "--force", "first", "second"], "Failed to uninstall casks"],
      [["uninstall", "--formula", "--force", "first", "second"], "Failed to uninstall formulae"],
      [["untap", "first/tap", "second/tap"], "Failed to untap"],
    ].product([false, nil])) do |(arguments, failure_message), result|
      context "with #{arguments.join(" ")} returning #{result.inspect}" do
        before do
          allow(Kernel).to receive(:system).with(HOMEBREW_BREW_FILE, *arguments).and_return(result)
          allow(described_class).to receive(:puts)
        end

        it "continues with the remaining cleanup steps" do
          aggregate_failures do
            expect(Kernel).to receive(:system).with(HOMEBREW_BREW_FILE, *uninstall_args)
            expect(Homebrew::Bundle::Npm).to receive(:cleanup!).with(["remaining"])
            described_class.cleanup(force: true, zap: arguments.include?("--zap"), dsl:)
          end
        end

        it "retains the failure after successful cleanup" do
          expect(Kernel).to receive(:system).with(HOMEBREW_BREW_FILE, "untap", "first/tap", "second/tap")
          expect_final_cleanup
          message = a_string_including(failure_message, "may have been removed")
          expect_cleanup_failure(message, zap: arguments.include?("--zap"))
        end
      end
    end

    context "when cask and formula commands fail" do
      before do
        %w[cask formula].each do |type|
          allow(Kernel).to receive(:system)
            .with(HOMEBREW_BREW_FILE, "uninstall", "--#{type}", "--force", "first", "second")
            .and_return(false)
        end
      end

      it "does not report successful removals" do
        expect { described_class.cleanup(force: true, dsl:, taps: false) }.not_to output(/Uninstalled/).to_stdout
      end
    end

    it "preserves failure set before cleanup" do
      Homebrew.failed = true
      allow(described_class).to receive(:puts)

      expect do
        described_class.cleanup(force: true, dsl:)
      end.not_to change(Homebrew, :failed?)
    end

    context "with a failing extension" do
      before do
        allow(Homebrew::Bundle::Npm).to receive(:package_manager_executable).and_return(Pathname("/usr/bin/false"))
        allow(described_class).to receive(:puts)
      end

      it "retains the failure after successful cleanup", :aggregate_failures do
        expect(Homebrew::Bundle::Npm).to receive(:cleanup!).ordered.and_call_original
        expect_final_cleanup
        expect_cleanup_failure(/Failed to uninstall npm packages: remaining/, casks: false,
                                                                              formulae: false, taps: false)
      end
    end
  end

  describe "#system_output_no_stderr" do
    it "discards stderr without closing it", :aggregate_failures do
      stdout = T.let(nil, T.nilable(String))
      expect do
        stdout = described_class.system_output_no_stderr(
          RUBY_PATH,
          "-e",
          '$stderr.puts "warning"; $stdout.puts "cleaned"',
        )
      end.not_to output.to_stderr_from_any_process

      expect(stdout).to eq("cleaned\n")
    end

    it "raises when the command fails" do
      expect do
        described_class.system_output_no_stderr(RUBY_PATH, "-e", "exit 1")
      end.to raise_error(ErrorDuringExecution)
    end
  end

  context "when running with force" do
    before do
      described_class.reset!
      allow(described_class).to receive_messages(
        casks_to_uninstall:    [],
        formulae_to_uninstall: %w[some_formula],
        taps_to_untap:         [],
      )
      allow(Homebrew::Bundle::VscodeExtension).to receive(:cleanup_items).and_return([])
      allow(Homebrew::Bundle::Flatpak).to receive(:cleanup_items).and_return([])
      allow(Kernel).to receive(:system).and_return(true)
      allow(described_class).to receive(:system_output_no_stderr).and_return("")
      allow_any_instance_of(Pathname).to receive(:read).and_return("")
    end

    it "marks Brewfile formulae as installed_on_request before uninstalling" do
      expect(Homebrew::Bundle).to receive(:mark_as_installed_on_request!)
      described_class.cleanup(force: true)
    end
  end
end
