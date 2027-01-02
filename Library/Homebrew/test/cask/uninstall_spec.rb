# typed: true
# frozen_string_literal: true

require "cask/uninstall"

RSpec.describe Cask::Uninstall, :cask do
  describe ".uninstall_casks" do
    it "displays the uninstallation progress" do
      caffeine = Cask::CaskLoader.from_path(cask_path("local-caffeine"))

      Cask::Installer.new(caffeine).install

      output = Regexp.new <<~EOS
        ==> Uninstalling Cask local-caffeine
        ==> Backing up App 'Caffeine.app' to '.*Caffeine.app'
        ==> Removing App '.*Caffeine.app'
        ==> Purging files for version 1.2.3 of Cask local-caffeine
      EOS

      expect { described_class.uninstall_casks(caffeine) }.to output(output).to_stdout
    end

    it "shows an error when a Cask is provided that's not installed" do
      caffeine = Cask::CaskLoader.from_path(cask_path("local-caffeine"))

      expect { described_class.uninstall_casks(caffeine) }
        .to raise_error(Cask::CaskNotInstalledError, /is not installed/)
    end

    it "tries anyway on a non-present Cask when --force is given" do
      caffeine = Cask::CaskLoader.from_path(cask_path("local-caffeine"))

      expect do
        described_class.uninstall_casks(caffeine, force: true)
      end.not_to raise_error
    end

    it "does not uninstall a pinned Cask", :aggregate_failures do
      caffeine = Cask::CaskLoader.from_path(cask_path("local-caffeine"))
      InstallHelper.stub_cask_installation(caffeine)
      caffeine.pin

      expect(Cask::Installer).not_to receive(:new)
      expect do
        described_class.uninstall_casks(caffeine)
      end.to output(/local-caffeine is pinned\. You must unpin it to uninstall\./).to_stderr

      expect(caffeine).to be_pinned
      caffeine.unpin
    end

    it "does not unpin a Cask during a forced dry run" do
      caffeine = Cask::CaskLoader.from_path(cask_path("local-caffeine"))
      InstallHelper.stub_cask_installation(caffeine)
      caffeine.pin

      expect { described_class.uninstall_casks(caffeine, force: true, dry_run: true) }
        .not_to change(caffeine, :pinned?).from(true)
    end

    it "unpins a pinned Cask when forced", :aggregate_failures do
      caffeine = Cask::CaskLoader.from_path(cask_path("local-caffeine"))
      InstallHelper.stub_cask_installation(caffeine)
      caffeine.pin

      expect(described_class.unpin_for_removal?(caffeine, force: true)).to be true
      expect(caffeine).not_to be_pinned
    end

    context "when uninstalling fails during a dry run" do
      after { Homebrew.failed = false }

      it "reports the error and carries on", :aggregate_failures do
        caffeine = Cask::CaskLoader.from_path(cask_path("local-caffeine"))
        InstallHelper.stub_cask_installation(caffeine)
        installer = instance_double(Cask::Installer)
        allow(installer).to receive(:uninstall).with(dry_run: true).and_raise(Cask::CaskError, "uninstall failed")
        allow(Cask::Installer).to receive(:new).and_return(installer)

        expect { expect(described_class.uninstall_casks(caffeine, dry_run: true)).to be_empty }
          .to output("Error: uninstall failed\n").to_stderr
        expect(Homebrew).to be_failed
      end
    end

    shared_context "with multiple installed Casks" do
      let(:caffeine) { Cask::CaskLoader.from_path(cask_path("local-caffeine")) }

      let(:transmission) { Cask::CaskLoader.from_path(cask_path("local-transmission-zip")) }

      before do
        Cask::Installer.new(caffeine).install
        Cask::Installer.new(transmission).install
      end
    end

    context "with multiple installed Casks" do
      include_context "with multiple installed Casks"

      it "uninstalls and unlinks both Casks", :aggregate_failures do
        expect([caffeine, transmission]).to all(be_installed)
        described_class.uninstall_casks(caffeine, transmission)
        expect([caffeine, transmission]).to all(have_attributes(installed?: false))
        expect(Pathname(caffeine.config.appdir).join("Transmission.app")).not_to exist
        expect(Pathname(transmission.config.appdir).join("Caffeine.app")).not_to exist
      end
    end

    context "with multiple installed Casks when one uninstall fails" do
      include_context "with multiple installed Casks"

      before do
        allow(Cask::Installer).to receive(:new).and_call_original
        allow(Cask::Installer).to receive(:new).with(caffeine,
                                                     anything).and_wrap_original do |_m, *_args, **_kwargs|
          instance = instance_double(Cask::Installer)
          allow(instance).to receive(:uninstall).and_raise(Cask::CaskError.new("caffeine uninstall failed"))
          instance
        end
      end

      it "continues uninstalling the remaining casks", :aggregate_failures do
        expect([caffeine, transmission]).to all(be_installed)
        expect { described_class.uninstall_casks(caffeine, transmission) }
          .to raise_error(Cask::CaskError, /caffeine uninstall failed/)

        expect(caffeine).to be_installed
        expect(transmission).not_to be_installed
      end
    end

    context "with a missing uninstall script" do
      let(:cask) { Cask::CaskLoader.from_path(cask_path("with-uninstall-script-app")) }

      before do
        allow(Sandbox).to receive(:use_for?).and_return(false)
        InstallHelper.stub_cask_installation(cask)
        FileUtils.rm_r(Pathname(cask.config.appdir).join("MyFancyApp.app"))
      end

      it "refuses to uninstall until retried with force", :aggregate_failures do
        expect(cask).to be_installed
        expect { described_class.uninstall_casks(cask) }
          .to raise_error(Cask::CaskError, /uninstall script .* does not exist/)
        expect { described_class.uninstall_casks(cask, force: true) }
          .to change(cask, :installed?).from(true).to(false)
      end
    end

    describe "when multiple versions of a cask are installed" do
      let(:token) { "versioned-cask" }
      let(:first_installed_version) { "1.2.3" }
      let(:last_installed_version) { "4.5.6" }
      let(:timestamped_versions) do
        [
          [first_installed_version, "123000"],
          [last_installed_version,  "456000"],
        ]
      end
      let(:caskroom_path) { Cask::Caskroom.path.join(token).tap(&:mkpath) }

      before do
        timestamped_versions.each do |timestamped_version|
          caskroom_path.join(".metadata", *timestamped_version, "Casks")
                       .tap(&:mkpath)
                       .join("#{token}.rb")
                       .open("w") do |caskfile|
                         caskfile.puts <<~RUBY
                           cask '#{token}' do
                             version '#{timestamped_version[0]}'
                           end
                         RUBY
                       end
          caskroom_path.join(timestamped_version[0]).mkpath
        end
      end

      it "uninstalls one version at a time", :aggregate_failures do
        described_class.uninstall_casks(Cask::Cask.new("versioned-cask"))

        expect(caskroom_path.join(first_installed_version)).to exist
        expect(caskroom_path.join(last_installed_version)).not_to exist
        expect(caskroom_path).to exist

        described_class.uninstall_casks(Cask::Cask.new("versioned-cask"))

        expect(caskroom_path.join(first_installed_version)).not_to exist
        expect(caskroom_path).not_to exist
      end
    end

    context "when Casks in Taps have been renamed or removed" do
      let(:app) { Cask::Config.new.appdir.join("ive-been-renamed.app") }
      let(:caskroom_path) { Cask::Caskroom.path.join("ive-been-renamed").tap(&:mkpath) }
      let(:saved_caskfile) do
        caskroom_path.join(".metadata", "latest", "timestamp", "Casks").join("ive-been-renamed.rb")
      end

      before do
        app.tap(&:mkpath)
           .join("Contents")
           .tap(&:mkpath)
           .join("Info.plist")
           .tap { |file| FileUtils.touch(file) }

        caskroom_path.mkpath

        saved_caskfile.dirname.mkpath

        File.write saved_caskfile, <<~RUBY
          cask 'ive-been-renamed' do
            version :latest

            app 'ive-been-renamed.app'
          end
        RUBY
      end

      it "can still uninstall them" do
        described_class.uninstall_casks(Cask::Cask.new("ive-been-renamed"))

        expect([app, caskroom_path]).to all(not_to_exist)
      end
    end

    context "when a removed Cask has incomplete installed metadata" do
      let(:token) { "removed-cask" }
      let(:caskroom_path) { Cask::Caskroom.path.join(token) }
      let(:saved_caskfile) do
        caskroom_path.join(".metadata", "1.0", "20250101000000.000", "Casks", "#{token}.json")
      end

      before do
        saved_caskfile.dirname.mkpath
        saved_caskfile.write("{}")
        allow(Homebrew::API).to receive_messages(cask_token?: false, cask_renames: {})
      end

      it "removes Homebrew's records and warns that installed files may remain", :aggregate_failures do
        expect do
          described_class.uninstall_casks(Cask::Cask.new(token))
        end.to output(/files installed by the Cask may remain/).to_stderr

        expect(caskroom_path).not_to exist
      end

      it "does not warn when uninstalling as part of an upgrade" do
        expect do
          Cask::Installer.new(Cask::Cask.new(token), upgrade: true).uninstall(successor: Cask::Cask.new(token))
        end.not_to output(/files installed by the Cask may remain/).to_stderr
      end
    end
  end

  describe ".check_dependent_casks" do
    test_each(%w[user/apps User/Apps homebrew/cask]) do |tap|
      it "matches dependencies qualified with #{tap} only for the requested tap" do
        app = Cask::Cask.new("app") { depends_on cask: ["#{tap}/helper", "other/tap/runtime"] }
        targets = %w[helper runtime].map { |token| Cask::Cask.new(token, tap: Tap.fetch(tap)) }
        allow(Cask::Caskroom).to receive(:casks).and_return([app, *targets])

        expect { described_class.check_dependent_casks(*targets, named_args: %w[helper runtime]) }
          .to output(/Refusing to uninstall helper\nbecause it is required by app/).to_stderr
      end
    end

    it "uses the installed tap when the uninstall target has none" do
      app = Cask::Cask.new("app") { depends_on cask: "user/apps/helper" }
      helper = Cask::Cask.new("helper", tap: Tap.fetch("user/apps"))
      allow(Cask::Caskroom).to receive(:casks).and_return([app, helper])

      expect { described_class.check_dependent_casks(Cask::Cask.new("helper"), named_args: ["helper"]) }
        .to output(/Refusing to uninstall helper\nbecause it is required by app/).to_stderr
    end

    it "matches a dependency on a bare old token" do
      app = Cask::Cask.new("app") { depends_on cask: "old-helper" }
      helper = Cask::Cask.new("helper", tap: Tap.fetch("user/apps"))
      allow(helper).to receive(:old_tokens).and_return(["old-helper"])
      allow(Cask::Caskroom).to receive(:casks).and_return([app, helper])

      expect { described_class.check_dependent_casks(helper) }.to output(/Refusing to uninstall helper/).to_stderr
    end

    it "prefers an installed token to a different cask's old token" do
      app = Cask::Cask.new("app") { depends_on cask: "helper" }
      renamed = Cask::Cask.new("new-helper", tap: Tap.fetch("user/apps"))
      allow(renamed).to receive(:old_tokens).and_return(["helper"])
      allow(Cask::Caskroom).to receive(:casks).and_return([app, Cask::Cask.new("helper"), renamed])

      expect { described_class.check_dependent_casks(renamed) }.not_to output.to_stderr
    end

    context "with a renamed cask still installed under its old token", :trust_store do
      let(:tap) { Tap.fetch("user/apps") }
      let(:helper) { Cask::Cask.new("old-helper", tap:, source: "stub") { version "1.0" } }

      before do
        InstallHelper.stub_cask_installation(helper)
        write_test_file(tap.path/"cask_renames.json", JSON.generate("old-helper" => "new-helper"))
        write_test_file(tap.cask_dir/"new-helper.rb", <<~RUBY)
          cask "new-helper" do
            version "1.0"
            depends_on cask: "runtime"
          end
        RUBY
        tap.clear_cache
        Homebrew::Trust.trust!(:tap, tap.name)
      end

      after { FileUtils.rm_rf tap.path.parent }

      test_each(%w[new-helper user/apps/new-helper]) do |ref|
        it "refuses to remove it when another cask depends on #{ref}" do
          app = Cask::Cask.new("app") { depends_on cask: ref }
          allow(Cask::Caskroom).to receive(:casks).and_return([app, *Cask::Caskroom.casks])

          expect { described_class.check_dependent_casks(helper) }
            .to output(/Refusing to uninstall old-helper\nbecause it is required by app,/).to_stderr
        end
      end

      it "ignores a dependency on another tap's cask with its new token" do
        app = Cask::Cask.new("app") { depends_on cask: "other/apps/new-helper" }
        allow(Cask::Caskroom).to receive(:casks).and_return([app, *Cask::Caskroom.casks])

        expect { described_class.check_dependent_casks(helper) }.not_to output.to_stderr
      end

      it "protects a dependent whose renamed token collides with the removal target" do
        other = Cask::Cask.new("new-helper", tap: Tap.fetch("other/apps"), source: "stub") { version "1.0" }
        InstallHelper.stub_cask_installation(other)
        app = Cask::Cask.new("app") { depends_on cask: "user/apps/new-helper" }
        allow(Cask::Caskroom).to receive(:casks).and_return([app, *Cask::Caskroom.casks])

        expect { described_class.check_dependent_casks(helper) }
          .to output(/Refusing to uninstall old-helper\nbecause it is required by app,/).to_stderr
      end

      it "does not count it as a dependent of a cask removed with it" do
        expect { described_class.check_dependent_casks(helper, Cask::Cask.new("runtime")) }.not_to output.to_stderr
      end
    end

    context "when trying to uninstall a cask with dependents" do
      let!(:depends_on_cask) { Cask::CaskLoader.from_path(cask_path("with-depends-on-cask")) }

      it "shows error message" do
        local_transmission = Cask::CaskLoader.from_path(cask_path("local-transmission-zip"))

        allow(Cask::Caskroom).to receive(:casks).and_return([depends_on_cask, local_transmission])

        output = <<~EOS
          Error: Refusing to uninstall local-transmission-zip
          because it is required by with-depends-on-cask, which is currently installed.
          You can override this and force removal with:
            brew uninstall --ignore-dependencies local-transmission-zip
        EOS

        expect { described_class.check_dependent_casks(local_transmission, named_args: ["local-transmission-zip"]) }
          .to output(output).to_stderr
      end
    end

    context "when trying to uninstall a cask with multiple dependents" do
      let(:local_transmission) { Cask::CaskLoader.from_path(cask_path("local-transmission-zip")) }

      before do
        depends_on_cask = Cask::CaskLoader.from_path(cask_path("with-depends-on-cask"))
        depends_on_cask_multiple = Cask::CaskLoader.from_path(cask_path("with-depends-on-cask-multiple"))

        allow(Cask::Caskroom).to receive(:casks).and_return([
          depends_on_cask,
          depends_on_cask_multiple,
          local_transmission,
        ])
      end

      it "shows error message" do
        output = <<~EOS
          Error: Refusing to uninstall local-transmission-zip
          because it is required by with-depends-on-cask and with-depends-on-cask-multiple, which are currently installed.
          You can override this and force removal with:
            brew uninstall --ignore-dependencies local-transmission-zip
        EOS

        expect { described_class.check_dependent_casks(local_transmission, named_args: ["local-transmission-zip"]) }
          .to output(output).to_stderr
      end
    end

    context "when trying to uninstall multiple casks with dependents" do
      let(:local_caffeine) { Cask::CaskLoader.from_path(cask_path("local-caffeine")) }

      let(:local_transmission) { Cask::CaskLoader.from_path(cask_path("local-transmission-zip")) }

      let(:named_args) { %w[local-transmission-zip local-caffeine] }

      before do
        depends_on_cask = Cask::CaskLoader.from_path(cask_path("with-depends-on-cask"))
        depends_on_everything = Cask::CaskLoader.from_path(cask_path("with-depends-on-everything"))
        local_caffeine
        local_transmission

        allow(Cask::Caskroom).to receive(:casks).and_return([
          depends_on_cask,
          depends_on_everything,
          local_caffeine,
          local_transmission,
        ])
      end

      it "shows error message" do
        output = <<~EOS
          Error: Refusing to uninstall local-transmission-zip and local-caffeine
          because they are required by with-depends-on-cask and with-depends-on-everything, which are currently installed.
          You can override this and force removal with:
            brew uninstall --ignore-dependencies local-transmission-zip local-caffeine
        EOS

        expect { described_class.check_dependent_casks(local_transmission, local_caffeine, named_args:) }
          .to output(output).to_stderr
      end
    end

    it "ignores unavailable formula dependencies of installed casks" do
      depends_on_unavailable_formula = Cask::CaskLoader.from_content(<<~RUBY)
        cask "with-unavailable-formula" do
          depends_on formula: "unavailable-formula"
        end
      RUBY
      local_transmission = Cask::CaskLoader.from_path(cask_path("local-transmission-zip"))

      allow(Cask::Caskroom).to receive(:casks).and_return([depends_on_unavailable_formula, local_transmission])

      expect { described_class.check_dependent_casks(local_transmission, named_args: ["local-transmission-zip"]) }
        .not_to output.to_stderr
    end

    it "does not output an error if no dependents found" do
      depends_on_cask = Cask::CaskLoader.from_path(cask_path("with-depends-on-cask"))
      local_transmission = Cask::CaskLoader.from_path(cask_path("local-transmission"))

      allow(Cask::Caskroom).to receive(:casks).and_return([depends_on_cask, local_transmission])

      expect { described_class.check_dependent_casks(depends_on_cask, named_args: ["with-depends-on-cask"]) }
        .not_to output.to_stderr
    end

    context "when the dependent is also being uninstalled" do
      let(:dependent_casks) do
        depends_on_cask = Cask::CaskLoader.from_path(cask_path("with-depends-on-cask"))
        local_transmission = Cask::CaskLoader.from_path(cask_path("local-transmission-zip"))

        allow(Cask::Caskroom).to receive(:casks).and_return([depends_on_cask, local_transmission])

        described_class.check_dependent_casks(
          local_transmission,
          depends_on_cask,
          named_args: ["local-transmission-zip", "with-depends-on-cask"],
        )
      end

      it "does not show an error" do
        expect { dependent_casks }.not_to output.to_stderr
      end
    end

    context "when a non-uninstalled cask depends on one being uninstalled" do
      let(:dependent_casks) do
        depends_on_cask = Cask::CaskLoader.from_path(cask_path("with-depends-on-cask"))
        depends_on_cask_multiple = Cask::CaskLoader.from_path(cask_path("with-depends-on-cask-multiple"))
        local_transmission = Cask::CaskLoader.from_path(cask_path("local-transmission-zip"))

        allow(Cask::Caskroom).to receive(:casks).and_return([
          depends_on_cask,
          depends_on_cask_multiple,
          local_transmission,
        ])

        described_class.check_dependent_casks(
          local_transmission,
          depends_on_cask,
          named_args: ["local-transmission-zip", "with-depends-on-cask"],
        )
      end

      it "still shows an error" do
        expect { dependent_casks }.to output(/Refusing to uninstall/).to_stderr
      end
    end

    context "when showing the error message" do
      let!(:depends_on_cask) { Cask::CaskLoader.from_path(cask_path("with-depends-on-cask")) }

      it "lists other named args" do
        local_transmission = Cask::CaskLoader.from_path(cask_path("local-transmission-zip"))
        named_args = %w[local-transmission-zip foo bar baz qux]

        allow(Cask::Caskroom).to receive(:casks).and_return([depends_on_cask, local_transmission])

        output = <<~EOS
          Error: Refusing to uninstall local-transmission-zip
          because it is required by with-depends-on-cask, which is currently installed.
          You can override this and force removal with:
            brew uninstall --ignore-dependencies local-transmission-zip foo bar baz qux
        EOS

        expect { described_class.check_dependent_casks(local_transmission, named_args:) }.to output(output).to_stderr
      end
    end
  end
end
