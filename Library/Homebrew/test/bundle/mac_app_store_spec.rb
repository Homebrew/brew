# typed: true
# frozen_string_literal: true

require "bundle"
require "bundle/dsl"
require "bundle/shared_examples/inventory"
require "bundle/extensions/mac_app_store"

RSpec.describe Homebrew::Bundle::MacAppStore do
  let(:inventory_output) { "123 Example café (1.0)\n" }
  let(:inventory_records) { [have_attributes(id: "123", name: "Example café")] }

  it_behaves_like "a checked package inventory"
  it_behaves_like "a checked inventory", :installed_packages

  describe "checked outdated inventory" do
    let(:inventory_records) { ["123"] }

    it_behaves_like "a checked inventory", :outdated_app_ids
  end

  describe "dumping" do
    subject(:dumper) { described_class }

    context "when mas is not installed" do
      before do
        described_class.reset!
        allow(described_class).to receive(:package_manager_executable).and_return(nil)
      end

      specify do
        expect(dumper).to have_attributes(apps: be_empty, dump: eql(""))
      end
    end

    context "when there is no apps" do
      before do
        described_class.reset!
        allow(described_class).to receive(:package_manager_executable).and_return(Pathname.new("mas"))
        allow(described_class).to receive(:command_output).with(Pathname("mas"), args: ["list"]).and_return("")
      end

      specify do
        expect(dumper).to have_attributes(apps: be_empty, dump: eql(""))
      end
    end

    context "when apps `foo`, `bar` and `baz` are installed" do
      before do
        described_class.reset!
        allow(described_class).to receive(:package_manager_executable).and_return(Pathname.new("mas"))
        allow(described_class).to receive(:command_output).with(Pathname("mas"), args: ["list"]).and_return(
          "123 foo (1.0)\n" \
          "456 bar (2.0)\n" \
          "789 baz (3.0)",
        )
      end

      it "returns list %w[foo bar baz]" do
        expect(dumper.apps).to eql([["123", "foo"], ["456", "bar"], ["789", "baz"]])
      end
    end

    context "when apps `foo`, `bar`, `baz` and `qux` are installed including right-justified IDs" do
      before do
        described_class.reset!
        allow(described_class).to receive(:package_manager_executable).and_return(Pathname.new("mas"))
        allow(described_class).to receive(:command_output).with(Pathname("mas"), args: ["list"])
                                                          .and_return("123 foo (1.0)\n456 bar (2.0)\n" \
                                                                      "789 baz (3.0)\n 10 qux (4.0)")
      end

      it "returns list %w[foo bar baz qux]" do
        expect(dumper.apps).to eql([["123", "foo"], ["456", "bar"], ["789", "baz"], ["10", "qux"]])
      end
    end

    context "with invalid app details" do
      let(:invalid_mas_output) do
        <<~HEREDOC
          497799835 Example App (9.2)
          425424353 Other App (4.0.0)
          08981434 iExample (10.1.8)
          409201541 Third App (7.1)
          123456789 123AppNameWithNumbers (1.0)
          409203825 Fourth App (5.1)
          944924917 Example App! (1.0)
          123456789 My (cool) app (1.0)
          987654321 an-app-i-use (2.1)
          123457867 App name with many spaces (1.0)
          893489734 my,comma,app (2.2)
          832423434 another_app_name (1.0)
          543213432 My App? (1.0)
          688963445 app;with;semicolons (1.0)
          123345384 my 😊 app (2.0)
          896732467 你好 (1.1)
          634324555 مرحبا (1.0)
          234324325 áéíóú (1.0)
          310633997 non>‎<printing>⁣<characters (1.0)
        HEREDOC
      end

      let(:expected_app_details_array) do
        [
          ["497799835", "Example App"],
          ["425424353", "Other App"],
          ["08981434", "iExample"],
          ["409201541", "Third App"],
          ["123456789", "123AppNameWithNumbers"],
          ["409203825", "Fourth App"],
          ["944924917", "Example App!"],
          ["123456789", "My (cool) app"],
          ["987654321", "an-app-i-use"],
          ["123457867", "App name with many spaces"],
          ["893489734", "my,comma,app"],
          ["832423434", "another_app_name"],
          ["543213432", "My App?"],
          ["688963445", "app;with;semicolons"],
          ["123345384", "my 😊 app"],
          ["896732467", "你好"],
          ["634324555", "مرحبا"],
          ["234324325", "áéíóú"],
          ["310633997", "non><printing><characters"],
        ]
      end

      let(:expected_mas_dumped_output) do
        <<~HEREDOC
          mas "123AppNameWithNumbers", id: 123456789
          mas "an-app-i-use", id: 987654321
          mas "another_app_name", id: 832423434
          mas "App name with many spaces", id: 123457867
          mas "app;with;semicolons", id: 688963445
          mas "Example App", id: 497799835
          mas "Example App!", id: 944924917
          mas "Fourth App", id: 409203825
          mas "iExample", id: 08981434
          mas "My (cool) app", id: 123456789
          mas "My App?", id: 543213432
          mas "my 😊 app", id: 123345384
          mas "my,comma,app", id: 893489734
          mas "non><printing><characters", id: 310633997
          mas "Other App", id: 425424353
          mas "Third App", id: 409201541
          mas "áéíóú", id: 234324325
          mas "مرحبا", id: 634324555
          mas "你好", id: 896732467
        HEREDOC
      end

      before do
        described_class.reset!
        allow(described_class).to receive(:package_manager_executable).and_return(Pathname.new("mas"))
        allow(SystemCommand).to receive(:run!)
          .with(Pathname("mas"), args: ["list"], print_stderr: false)
          .and_return(instance_double(SystemCommand::Result, stdout: invalid_mas_output))
      end

      specify do
        expect(dumper).to have_attributes(
          apps: eql(expected_app_details_array),
          dump: eq(expected_mas_dumped_output.strip),
        )
      end
    end

    context "with the new format after mas-cli/mas#339" do
      let(:new_mas_output) do
        <<~HEREDOC
          1440147259  Example Browser App  (1.9.13)
          497799835   Example App          (12.5)
          425424353   Other App            (4.3.1)
        HEREDOC
      end

      let(:expected_app_details_array) do
        [
          ["1440147259", "Example Browser App"],
          ["497799835", "Example App"],
          ["425424353", "Other App"],
        ]
      end

      before do
        described_class.reset!
        allow(described_class).to receive(:package_manager_executable).and_return(Pathname.new("mas"))
        allow(described_class).to receive(:command_output).with(Pathname("mas"),
                                                                args: ["list"]).and_return(new_mas_output)
      end

      it "parses the app names without trailing whitespace" do
        expect(dumper.apps).to eql(expected_app_details_array)
      end
    end

    context "with the 8.0.0+ format" do
      let(:new_mas_output) do
        <<~HEREDOC
          1440147259  Example Browser App  1.9.13
           497799835  Example App          12.5
           425424353  Other App            4.3.1
        HEREDOC
      end

      let(:expected_app_details_array) do
        [
          ["1440147259", "Example Browser App"],
          ["497799835", "Example App"],
          ["425424353", "Other App"],
        ]
      end

      before do
        described_class.reset!
        allow(described_class).to receive(:package_manager_executable).and_return(Pathname.new("mas"))
        allow(described_class).to receive(:command_output).with(Pathname("mas"),
                                                                args: ["list"]).and_return(new_mas_output)
      end

      it "parses the app versions without parentheses" do
        expect(dumper.apps).to eql(expected_app_details_array)
      end
    end
  end

  describe "installing" do
    before do
      stub_formula_loader formula("mas") {
        T.bind(self, T.class_of(Formula))
        url "mas-1.0"
      }
    end

    describe ".installed_app_ids" do
      it "queries installed app IDs through the checked command", :aggregate_failures do
        described_class.reset!
        allow(described_class).to receive(:package_manager_executable).and_return(Pathname("mas"))
        expect(SystemCommand).to receive(:run!).with(Pathname("mas"), args: ["list"], print_stderr: false)
                                               .and_return(instance_double(SystemCommand::Result, stdout: ""))

        expect(described_class.installed_app_ids).to eq([])
      end
    end

    describe ".app_id_installed_and_up_to_date?" do
      it "returns result", :aggregate_failures do
        allow(described_class).to receive_messages(installed_app_ids: [123, 456],
                                                   outdated_app_ids:  [456])
        expect(described_class.app_id_installed_and_up_to_date?(123)).to be(true)
        expect(described_class.app_id_installed_and_up_to_date?(456)).to be(false)
      end
    end

    context "when mas is not installed" do
      before do
        allow(described_class).to receive(:package_manager_executable).and_return(nil)
      end

      it "tries to install mas", :aggregate_failures do
        expect(Homebrew::Bundle).to receive(:system).with(HOMEBREW_BREW_FILE, "install", "mas",
                                                          verbose: false).and_return(true)
        expect { described_class.preinstall!("foo", 123) }.to raise_error(RuntimeError)
      end

      it ".outdated_app_ids does not shell out" do
        expect(described_class).not_to receive(:command_output)
        described_class.reset!
        described_class.outdated_app_ids
      end
    end

    context "when mas is installed" do
      before do
        allow(described_class).to receive(:package_manager_executable).and_return(Pathname.new("mas"))
      end

      it ".outdated_app_ids returns app ids", :aggregate_failures do
        expect(described_class).to receive(:command_output).with(Pathname("mas"),
                                                                 args: ["outdated"]).and_return(inventory_output)
        described_class.reset!
        expect(described_class.outdated_app_ids).to eq(["123"])
      end

      it "skips when app is installed", :aggregate_failures do
        allow(described_class).to receive_messages(installed_app_ids: [123], outdated_app_ids: [])

        expect(Homebrew::Bundle).not_to receive(:system)
        expect(described_class.preinstall!("foo", 123)).to be(false)
      end

      it "upgrades when app is outdated", :aggregate_failures do
        allow(described_class).to receive_messages(installed_app_ids: [123], outdated_app_ids: [123])

        expect(Homebrew::Bundle).to receive(:system).with(Pathname("mas"), "upgrade", "123", verbose: false)
                                                    .and_return(true)
        expect(described_class.preinstall!("foo", 123)).to be(true)
        expect(described_class.install!("foo", 123)).to be(true)
      end

      it "upgrades installed apps in one native batch", :aggregate_failures do
        allow(described_class).to receive_messages(installed_app_ids: [123], outdated_app_ids: [123])
        entries = [Homebrew::Bundle::Dsl::Entry.new(:mas, "foo", id: 123)]

        expect(Homebrew::Bundle).to receive(:system).with(Pathname("mas"), "upgrade", "123", verbose: false)
                                                    .and_return(true)
        expect(described_class.install_batch!(entries)).to be(true)
      end
    end

    context "when mas is installed and the app is missing" do
      before do
        allow(described_class).to receive(:package_manager_executable).and_return(Pathname.new("mas"))
        allow(described_class).to receive_messages(installed_app_ids: [], apps: [])
      end

      it "installs app", :aggregate_failures do
        expect(Homebrew::Bundle).to receive(:system).with(Pathname("mas"), "install", "123", verbose: false)
                                                    .and_return(true)
        expect(described_class.preinstall!("foo", 123)).to be(true)
        expect(described_class.install!("foo", 123)).to be(true)
      end

      it "falls back to `mas get` when `mas install` fails", :aggregate_failures do
        expect(Homebrew::Bundle).to receive(:system).with(Pathname("mas"), "install", "123", verbose: false)
                                                    .and_return(false)
        expect(Homebrew::Bundle).to receive(:system).with(Pathname("mas"), "get", "123", verbose: false)
                                                    .and_return(true)
        expect(described_class.preinstall!("foo", 123)).to be(true)
        expect(described_class.install!("foo", 123)).to be(true)
      end

      it "installs multiple apps in one native batch", :aggregate_failures do
        entries = [
          Homebrew::Bundle::Dsl::Entry.new(:mas, "foo", id: 123),
          Homebrew::Bundle::Dsl::Entry.new(:mas, "bar", id: 456),
        ]
        expect(described_class.batch_installable?("foo", id: 123)).to be(true)
        expect(Homebrew::Bundle).to receive(:system).with(Pathname("mas"), "install", "123", "456", verbose: false)
                                                    .and_return(true)

        expect(described_class.install_batch!(entries, verbose: false)).to be(true)
      end

      it "falls back to `mas get` when a native batch `mas install` fails", :aggregate_failures do
        entries = [
          Homebrew::Bundle::Dsl::Entry.new(:mas, "foo", id: 123),
          Homebrew::Bundle::Dsl::Entry.new(:mas, "bar", id: 456),
        ]
        expect(Homebrew::Bundle).to receive(:system).with(Pathname("mas"), "install", "123", "456", verbose: false)
                                                    .and_return(false)
        expect(Homebrew::Bundle).to receive(:system).with(Pathname("mas"), "get", "123", "456", verbose: false)
                                                    .and_return(true)

        expect(described_class.install_batch!(entries)).to be(true)
      end
    end
  end

  describe "cleanup" do
    before do
      described_class.reset!
      allow(described_class).to receive_messages(package_manager_executable: Pathname.new("mas"), packages: [
        Homebrew::Bundle::MacAppStore::App.new(id: "123", name: "foo"),
        Homebrew::Bundle::MacAppStore::App.new(id: "456", name: "bar"),
        Homebrew::Bundle::MacAppStore::App.new(id: "0", name: "unidentified-app"),
      ])
    end

    it "returns apps not in Brewfile entries by ID" do
      entries = [Homebrew::Bundle::Dsl::Entry.new(:mas, "renamed foo", id: 123)]
      items = described_class.cleanup_items(entries)

      expect(items.map { |item| described_class.cleanup_item_name(item) }).to eql(["bar (456)"])
    end

    it "uninstalls apps by ID", :aggregate_failures do
      items = described_class.cleanup_items([Homebrew::Bundle::Dsl::Entry.new(:mas, "foo", id: 123)])
      expect(Homebrew::Bundle).to receive(:system).with(Pathname("mas"), "uninstall", "456", verbose: false)
                                                  .and_return(true)

      expect { described_class.cleanup!(items) }.to output("Uninstalled 1 app\n").to_stdout
    end

    context "with a failed removal" do
      let(:items) { described_class.cleanup_items([Homebrew::Bundle::Dsl::Entry.new(:mas, "foo", id: 123)]) }
      let(:failed_removal) do
        message = a_string_including("Failed to uninstall Mac App Store dependencies: bar (456)")
        change(Homebrew, :failed?).from(false)
                                  .to(true)
                                  .and(output(message).to_stderr)
                                  .and(output("Uninstalled 0 apps\n").to_stdout)
      end

      before do
        Homebrew.failed = false
        ENV["PATH"] = "/usr/bin:/bin"
      end

      it "reports the app name without changing PATH", :aggregate_failures do
        expect(Homebrew::Bundle).to receive(:system).with(Pathname("mas"), "uninstall", "456", verbose: false) do
          expect(ENV.fetch("PATH")).to eq("/usr/bin:/bin")
          false
        end
        expect { described_class.cleanup!(items) }.to failed_removal
      end
    end
  end
end
