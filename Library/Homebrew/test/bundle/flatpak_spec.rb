# typed: true
# frozen_string_literal: true

require "bundle"
require "bundle/dsl"
require "bundle/shared_examples/inventory"
require "bundle/shared_examples/upgradable_extension"
require "bundle/extensions/flatpak"

RSpec.describe Homebrew::Bundle::Flatpak do
  let(:inventory_records) { ["Example.App"] }
  let(:inventory_output) { "Example.App\tflathub\n" }

  describe "upgrades" do
    before do
      allow(Homebrew::Bundle::Skipper).to receive(:skip?).and_return(false)
    end

    it_behaves_like "an upgradable extension", "Example.App"

    it "updates an installed app without changing its remote" do
      allow(described_class).to receive_messages(package_manager_executable: Pathname("flatpak"),
                                                 package_installed?:         true)
      expect(Homebrew::Bundle).to receive(:system)
        .with("flatpak", "update", "-y", "--noninteractive", "Example.App", verbose: false)
        .and_return(true)
      described_class.install!("Example.App", remote: "https://example.com/app.flatpakref")
    end

    it "updates installed apps in native batches" do
      allow(described_class).to receive_messages(package_manager_executable: Pathname("flatpak"),
                                                 package_installed?:         true)
      expect(Homebrew::Bundle).to receive(:system)
        .with("flatpak", "update", "-y", "--noninteractive", "Example.App", verbose: false)
        .and_return(true)
      described_class.install_batch!([described_class.entry("Example.App")])
    end
  end

  describe ".package_outdated?" do
    before do
      allow(described_class).to receive(:package_manager_executable).and_return(Pathname("flatpak"))
      allow(described_class).to receive(:command_output)
        .with(Pathname("flatpak"), args: ["remote-ls", "--app", "--updates", "--columns=application"])
        .and_return("Example.App\nOther.App\n")
    end

    it "checks native available updates" do
      expect(described_class.package_outdated?("Example.App")).to be(true)
    end

    it "matches full application IDs" do
      expect(described_class.package_outdated?("Example")).to be(false)
    end
  end

  describe "checked remote inventory" do
    let(:inventory_output) { "flathub\thttps://example.com/repo/\n" }
    let(:inventory_records) { { "flathub" => "https://example.com/repo/" } }

    it_behaves_like "a checked inventory", :remote_urls, empty_inventory: {}
  end

  describe "remote row line endings" do
    before do
      described_class.reset!
    end

    after do
      described_class.reset!
    end

    it "reads a remote URL from an LF row before the final row" do
      allow(described_class).to receive(:command_output)
        .with("flatpak", args: ["remote-list", "--system", "--columns=name,url"])
        .and_return("flathub\thttps://example.com/repo/\nother\thttps://example.com/other/\n")

      expect(described_class.get_remote_url("flatpak", "flathub")).to eq("https://example.com/repo/")
    end

    it "returns no URL for a remote that is not configured" do
      allow(SystemCommand).to receive(:run!)
        .with("flatpak", args: ["remote-list", "--system", "--columns=name,url"], print_stderr: false)
        .and_return(instance_double(SystemCommand::Result, stdout: "flathub\thttps://example.com/repo/\n"))

      expect(described_class.get_remote_url("flatpak", "example-beta")).to be_nil
    end

    it "reads an installed origin from an LF row before the final row" do
      allow(Homebrew::Bundle).to receive(:system).and_return(true)
      allow(described_class).to receive(:command_output)
        .with("flatpak", args: ["list", "--app", "--columns=application,origin"])
        .and_return("Example.App\texample-origin\nOther.App\tother-origin\n")

      described_class.install_flatpakref!("flatpak", "Example.App", "https://example.com/app.flatpakref",
                                          verbose: false)

      expect(described_class.installed_packages)
        .to eq([{ name: "Example.App", remote: "example-origin", remote_url: nil }])
    end
  end

  describe "remote discovery failures" do
    let(:flatpak) { mktmpdir/"flatpak" }
    let(:successful_inventory_script) do
      <<~SH
        #!/bin/sh
        case "$1" in
          list) printf 'Example.App\\tflathub\\n' ;;
          remote-list) printf 'flathub\\thttps://example.com/repo/\\n' ;;
          *) exit 2 ;;
        esac
      SH
    end

    before do
      described_class.reset!
      flatpak.write <<~SH
        #!/bin/sh
        if [ "$1" = list ]; then printf 'Example.App\\tflathub\\n'; exit 0; fi
        printf '%s\\n' 'remote unavailable' >&2
        exit 2
      SH
      flatpak.chmod 0755
      allow(described_class).to receive(:package_manager_executable).and_return(flatpak)
    end

    after do
      described_class.reset!
    end

    it "rejects remote failure after a successful package listing" do
      expect { described_class.packages }.to raise_error(ErrorDuringExecution, /remote unavailable/)
    end

    it "retries remote discovery without reset", :aggregate_failures do
      expect { described_class.packages }.to raise_error(ErrorDuringExecution)
      flatpak.write successful_inventory_script
      expect(described_class.packages_with_remotes)
        .to eq([{ name: "Example.App", remote: "flathub", remote_url: "https://example.com/repo/" }])
    end

    it "reports refresh failure after installation without reinstalling", :aggregate_failures do
      flatpak.write successful_inventory_script
      described_class.packages
      expect(Homebrew::Bundle).to receive(:system).once.and_return(true)
      flatpak.write "#!/bin/sh\nexit 2\n"
      expect do
        described_class.install_flatpakref!(flatpak.to_s, "Example.App", "https://example.com/app.flatpakref",
                                            verbose: false)
      end.to raise_error(ErrorDuringExecution)
      flatpak.write "#!/bin/sh\nexit 0\n"
      expect(described_class.packages).to eq([])
    end
  end

  describe "checked inventory" do
    before do
      allow(described_class).to receive(:remote_urls).and_return({})
    end

    it_behaves_like "a checked package inventory"

    context "with installed records" do
      let(:inventory_records) { [{ name: "Example.App", remote: "flathub", remote_url: nil }] }

      it_behaves_like "a checked inventory", :installed_packages
    end
  end

  describe "cleanup" do
    before do
      Homebrew.failed = false
      ENV["PATH"] = "/usr/bin:/bin"
      allow(described_class).to receive(:package_manager_executable).and_return(Pathname("/example/bin/flatpak"))
    end

    def expect_partial_failure(result)
      uninstall = ["/example/bin/flatpak", "uninstall", "-y", "--system"]
      expect(Kernel).to receive(:system).with(*uninstall, "org.example.App").ordered do
        expect(ENV.fetch("PATH")).to eq("/usr/bin:/bin")
        result
      end
      expect(Kernel).to receive(:system).with(*uninstall, "org.example.Second").ordered.and_return(true)

      expect { described_class.cleanup!(%w[org.example.App org.example.Second]) }.to(
        change(Homebrew, :failed?).from(false)
          .to(true)
          .and(output(a_string_including("Failed to uninstall Flatpak packages: org.example.App")).to_stderr)
          .and(output("Uninstalled 1 flatpak\n").to_stdout),
      )
    end

    it "continues with the resolved executable and unchanged environment after failure", :aggregate_failures do
      expect_partial_failure(false)
    end

    it "continues with the resolved executable and unchanged environment after a launch error", :aggregate_failures do
      expect_partial_failure(nil)
    end
  end

  describe "checking" do
    subject(:checker) { described_class.new }

    before do
      allow(described_class).to receive_messages(package_outdated?: false, package_installed?: false)
    end

    describe "#installed_and_up_to_date?" do
      it "returns false when package is not installed" do
        expect(checker.installed_and_up_to_date?("org.example.App")).to be(false)
      end

      it "returns true when package is installed" do
        allow(described_class).to receive(:package_installed?).and_return(true)
        expect(checker.installed_and_up_to_date?("org.example.App")).to be(true)
      end

      it "3-tier remote handling checks Tier 1 package with default remote (flathub)" do
        allow(described_class).to receive(:package_installed?)
          .with("org.example.App", remote: "flathub")
          .and_return(true)

        result = checker.installed_and_up_to_date?(
          { name: "org.example.App", options: {} },
        )
        expect(result).to be(true)
      end

      it "3-tier remote handling checks Tier 1 package with named remote" do
        allow(described_class).to receive(:package_installed?)
          .with("org.example.App", remote: "example-remote")
          .and_return(true)

        result = checker.installed_and_up_to_date?(
          { name: "org.example.App", options: { remote: "example-remote" } },
        )
        expect(result).to be(true)
      end

      it "3-tier remote handling checks Tier 2 package with URL remote (resolves to single-app remote)" do
        allow(described_class).to receive(:package_installed?)
          .with("org.example.SourceApp", remote: "org.example.SourceApp-origin")
          .and_return(true)

        result = checker.installed_and_up_to_date?(
          { name: "org.example.SourceApp", options: { remote: "https://example.com/beta-repo/" } },
        )
        expect(result).to be(true)
      end

      it "3-tier remote handling checks Tier 2 package with .flatpakref by name only" do
        allow(described_class).to receive(:package_installed?).with("org.example.App", with: nil).and_return(true)

        result = checker.installed_and_up_to_date?(
          { name: "org.example.App", options: { remote: "https://example.com/app.flatpakref" } },
        )
        expect(result).to be(true)
      end

      it "3-tier remote handling checks Tier 3 package with URL and remote name" do
        allow(described_class).to receive(:package_installed?)
          .with("org.example.SourceApp", remote: "example-beta")
          .and_return(true)

        result = checker.installed_and_up_to_date?(
          { name:    "org.example.SourceApp",
            options: { remote: "example-beta", url: "https://example.com/beta-repo/" } },
        )
        expect(result).to be(true)
      end
    end

    describe "#failure_reason" do
      it "returns the correct failure message" do
        expect(checker.failure_reason("org.example.App", no_upgrade: false))
          .to eq("Flatpak org.example.App needs to be installed.")
      end

      it "returns the correct failure message for hash package" do
        expect(checker.failure_reason({ name: "org.example.App", options: {} }, no_upgrade: false))
          .to eq("Flatpak org.example.App needs to be installed.")
      end
    end

    context "when on macOS", :needs_macos do
      it "flatpak is not available" do
        expect(described_class.package_manager_installed?).to be(false)
      end
    end
  end

  describe "dumping" do
    subject(:dumper) { described_class }

    context "when flatpak is not installed" do
      before do
        described_class.reset!
        allow(described_class).to receive(:package_manager_executable).and_return(nil)
      end

      it "returns an empty list and dumps an empty string" do
        expect(dumper).to have_attributes(packages: be_empty, dump: eql(""))
      end
    end

    shared_context "when flatpak is installed" do
      before do
        described_class.reset!
        allow(described_class).to receive(:package_manager_executable).and_return(Pathname.new("flatpak"))
      end
    end

    context "when flatpak is installed" do
      include_context "when flatpak is installed"

      it "returns remote URLs" do
        allow(described_class).to receive(:command_output)
          .with(Pathname("flatpak"), args: ["remote-list", "--system", "--columns=name,url"])
          .and_return("flathub\thttps://dl.flathub.org/repo/\nexample-remote\thttps://example.com/other-repo/\n")
        expect(dumper.remote_urls).to eql({
          "flathub"        => "https://dl.flathub.org/repo/",
          "example-remote" => "https://example.com/other-repo/",
        })
      end

      it "3-tier dump format dumps Tier 1 packages without remote (flathub default)" do
        allow(dumper).to receive(:packages_with_remotes).and_return([
          { name: "org.example.App", remote: "flathub", remote_url: "https://dl.flathub.org/repo/" },
          { name: "com.example.OtherApp", remote: "flathub", remote_url: "https://dl.flathub.org/repo/" },
        ])
        expect(dumper.dump).to eql("flatpak \"org.example.App\"\nflatpak \"com.example.OtherApp\"")
      end

      it "3-tier dump format dumps Tier 2 packages with URL only (single-app remote)" do
        allow(dumper).to receive(:packages_with_remotes).and_return([
          { name: "org.example.SourceApp", remote: "org.example.SourceApp-origin",
            remote_url: "https://example.com/beta-repo/" },
        ])
        expect(dumper.dump).to eql(
          "flatpak \"org.example.SourceApp\", remote: \"https://example.com/beta-repo/\"",
        )
      end

      it "3-tier dump format dumps Tier 2 packages with remote name if URL not available" do
        allow(dumper).to receive(:packages_with_remotes).and_return([
          { name: "org.example.App", remote: "org.example.App-origin", remote_url: nil },
        ])
        expect(dumper.dump).to eql(
          "flatpak \"org.example.App\", remote: \"org.example.App-origin\"",
        )
      end

      it "3-tier dump format dumps Tier 3 packages with remote name and URL (shared remote)" do
        allow(dumper).to receive(:packages_with_remotes).and_return([
          { name: "org.example.SourceApp", remote: "example-beta",
            remote_url: "https://example.com/beta-repo/" },
        ])
        expect(dumper.dump).to eql(
          "flatpak \"org.example.SourceApp\", remote: \"example-beta\", url: \"https://example.com/beta-repo/\"",
        )
      end

      it "3-tier dump format dumps named remote without URL when URL is not available" do
        allow(dumper).to receive(:packages_with_remotes).and_return([
          { name: "com.custom.App", remote: "custom-repo", remote_url: nil },
        ])
        expect(dumper.dump).to eql(
          "flatpak \"com.custom.App\", remote: \"custom-repo\"",
        )
      end
    end

    context "when flatpak is installed with remotes and URLs" do
      include_context "when flatpak is installed"

      before do
        allow(described_class).to receive(:command_output)
          .with(Pathname("flatpak"), args: ["list", "--app", "--columns=application,origin"])
          .and_return("org.example.App\tflathub\ncom.example.OtherApp\tflathub\n")
      end

      it "returns package list" do
        allow(described_class).to receive(:command_output)
          .with(Pathname("flatpak"), args: ["remote-list", "--system", "--columns=name,url"])
          .and_return("flathub\thttps://dl.flathub.org/repo/\n")
        expect(dumper.packages_with_remotes).to eql([
          { name: "com.example.OtherApp", remote: "flathub", remote_url: "https://dl.flathub.org/repo/" },
          { name: "org.example.App", remote: "flathub", remote_url: "https://dl.flathub.org/repo/" },
        ])
      end
    end

    context "when flatpak is installed with package metadata" do
      include_context "when flatpak is installed"

      before do
        allow(described_class).to receive(:command_output)
          .with(Pathname("flatpak"), args: ["list", "--app", "--columns=application,origin"])
          .and_return("org.example.App\tflathub\ncom.example.OtherApp\tflathub\n")
      end

      it "returns package names only" do
        allow(described_class).to receive(:command_output)
          .with(Pathname("flatpak"), args: ["remote-list", "--system", "--columns=name,url"])
          .and_return("flathub\thttps://dl.flathub.org/repo/\n")
        expect(dumper.packages).to eql(["com.example.OtherApp", "org.example.App"])
      end
    end

    context "when flatpak is installed with mixed packages" do
      include_context "when flatpak is installed"

      before do
        allow(dumper).to receive(:packages_with_remotes).and_return([
          { name: "com.example.OtherApp", remote: "flathub", remote_url: "https://dl.flathub.org/repo/" },
          { name: "org.example.SourceApp", remote: "org.example.SourceApp-origin",
            remote_url: "https://example.com/beta-repo/" },
          { name: "io.example.ThirdApp", remote: "example-beta",
            remote_url: "https://example.com/beta-repo/" },
        ])
      end

      it "dumps all three tiers" do
        expect(dumper.dump).to eql(
          "flatpak \"com.example.OtherApp\"\n" \
          "flatpak \"org.example.SourceApp\", remote: \"https://example.com/beta-repo/\"\n" \
          "flatpak \"io.example.ThirdApp\", remote: \"example-beta\", url: \"https://example.com/beta-repo/\"",
        )
      end
    end

    context "when flatpak is installed without origin" do
      include_context "when flatpak is installed"

      before do
        allow(described_class).to receive(:command_output)
          .with(Pathname("flatpak"), args: ["list", "--app", "--columns=application,origin"])
          .and_return("org.example.App\n")
      end

      it "handles packages" do
        allow(described_class).to receive(:command_output)
          .with(Pathname("flatpak"), args: ["remote-list", "--system", "--columns=name,url"])
          .and_return("flathub\thttps://dl.flathub.org/repo/\n")
        expect(dumper.packages_with_remotes).to eql([
          { name: "org.example.App", remote: "flathub", remote_url: "https://dl.flathub.org/repo/" },
        ])
      end
    end
  end

  describe "installing" do
    def expect_flatpak_install(remote, *apps)
      expect(Homebrew::Bundle).to receive(:system)
        .with("flatpak", "install", "-y", "--system", remote, *apps, verbose: false)
        .and_return(true)
    end

    def expect_flatpak_remote(remote)
      expect(Homebrew::Bundle).to receive(:system)
        .with("flatpak", "remote-add", "--if-not-exists", "--system", "--no-gpg-verify", remote,
              "https://example.com/beta-repo/", verbose: false)
        .and_return(true)
    end

    before do
      allow(described_class).to receive(:package_outdated?).and_return(false)
    end

    context "when Flatpak is not installed" do
      before do
        described_class.reset!
        allow(described_class).to receive(:package_manager_executable).and_return(nil)
      end

      it "fails with installation guidance without attempting installation", :aggregate_failures do
        expect(Homebrew::Bundle).not_to receive(:system)
        expect(described_class.preinstall!("org.example.App")).to be(true)
        expect { expect(described_class.install!("org.example.App")).to be(false) }
          .to output(/flatpak is not installed.*distribution's package manager/).to_stderr
      end
    end

    describe "native batches" do
      before do
        allow(described_class).to receive_messages(installed_packages:         [],
                                                   package_manager_executable: Pathname.new("flatpak"))
      end

      it "installs refs sharing a remote in one batch", :aggregate_failures do
        entries = [
          Homebrew::Bundle::Dsl::Entry.new(:flatpak, "org.example.App", remote: "flathub"),
          Homebrew::Bundle::Dsl::Entry.new(:flatpak, "org.example.OtherApp", remote: "flathub"),
        ]
        expect(described_class.batch_installable?("org.example.App", remote: "flathub")).to be(true)
        expect(Homebrew::Bundle).to receive(:system)
          .with("flatpak", "install", "-y", "--system", "flathub",
                "org.example.App", "org.example.OtherApp", verbose: false)
          .and_return(true)

        expect(described_class.install_batch!(entries, verbose: false)).to be(true)
      end

      it "does not batch entries that need their own remote" do
        expect(described_class.batch_installable?(
                 "org.example.SourceApp",
                 remote: "https://example.com/beta-repo/",
               )).to be(false)
      end
    end

    context "when Flatpak is installed" do
      before do
        allow(described_class).to receive(:package_manager_executable).and_return(Pathname.new("flatpak"))
      end

      it "skips when package is installed", :aggregate_failures do
        allow(described_class).to receive(:installed_packages)
          .and_return([{ name: "org.example.App", remote: "flathub" }])

        expect(Homebrew::Bundle).not_to receive(:system)
        expect(described_class.preinstall!("org.example.App")).to be(false)
      end

      it "matches the remote of an installed package when one is given", :aggregate_failures do
        allow(described_class).to receive(:installed_packages)
          .and_return([{ name: "org.example.App", remote: "flathub" }])

        expect(described_class.package_installed?("org.example.App", remote: "flathub")).to be(true)
        expect(described_class.package_installed?("org.example.App", remote: "example-beta")).to be(false)
      end
    end

    shared_context "when Flatpak is installed and package is not installed" do
      before do
        allow(described_class).to receive_messages(package_manager_executable: Pathname.new("flatpak"),
                                                   installed_packages:         [])
      end
    end

    context "when Flatpak is installed and package is not installed" do
      include_context "when Flatpak is installed and package is not installed"

      let(:different_url) { "https://different.url/repo/" }
      let(:source_url) { "https://example.com/beta-repo/" }

      it "Tier 1: no URL (flathub default) installs package from flathub", :aggregate_failures do
        expect(Homebrew::Bundle).to \
          receive(:system).with("flatpak", "install", "-y", "--system", "flathub", "org.example.App", verbose: false)
                          .and_return(true)
        expect(described_class.preinstall!("org.example.App")).to be(true)
        expect(described_class.install!("org.example.App")).to be(true)
      end

      it "Tier 1: no URL (flathub default) installs package from named remote", :aggregate_failures do
        expect_flatpak_install("example-remote", "org.example.App")
        expect(described_class.preinstall!("org.example.App", remote: "example-remote")).to be(true)
        expect(described_class.install!("org.example.App", remote: "example-remote")).to be(true)
      end

      def install_source_app(remote, **options)
        described_class.install!("org.example.SourceApp", remote:, **options)
      end

      it "Tier 2: URL only (single-app remote) creates single-app remote with -origin suffix", :aggregate_failures do
        allow(described_class).to receive(:get_remote_url).and_return(nil)
        expect_flatpak_remote("org.example.SourceApp-origin")
        expect_flatpak_install("org.example.SourceApp-origin", "org.example.SourceApp")
        expect(described_class.preinstall!("org.example.SourceApp", remote: source_url)).to be(true)
        expect(install_source_app(source_url)).to be(true)
      end

      it "Tier 3: URL + name (shared remote) creates named shared remote", :aggregate_failures do
        allow(described_class).to receive(:get_remote_url).and_return(nil)
        expect_flatpak_remote("example-beta")
        expect_flatpak_install("example-beta", "org.example.SourceApp")
        expect(install_source_app("example-beta", url: source_url)).to be(true)
      end

      it "Tier 3: URL + name (shared remote) warns but uses existing remote with different URL",
         :aggregate_failures do
        allow(described_class).to receive(:get_remote_url).with(anything, "example-beta").and_return(different_url)

        # Should NOT try to add remote (uses existing)
        expect(Homebrew::Bundle).not_to receive(:system).with("flatpak", "remote-add", any_args)
        # Should NOT try to delete remote (user explicitly named it)
        expect(Homebrew::Bundle).not_to receive(:system).with("flatpak", "remote-delete", any_args)
        expect_flatpak_install("example-beta", "org.example.SourceApp")
        expect(install_source_app("example-beta", url: source_url)).to be(true)
      end

      it "Tier 3: URL + name (shared remote) reuses existing shared remote when URL matches", :aggregate_failures do
        allow(described_class).to receive(:get_remote_url).with(anything, "example-beta")
                                                          .and_return(source_url)

        # Should NOT try to add remote (already exists with same URL)
        expect(Homebrew::Bundle).not_to receive(:system).with("flatpak", "remote-add", any_args)
        expect_flatpak_install("example-beta", "org.example.SourceApp")
        expect(install_source_app("example-beta", url: source_url)).to be(true)
      end

      it "Tier 3: URL + name (shared remote) adds a .flatpakrepo remote with GPG verification",
         :aggregate_failures do
        allow(described_class).to receive(:get_remote_url).and_return(nil)
        expect(Homebrew::Bundle).to receive(:system)
          .with("flatpak", "remote-add", "--if-not-exists", "--system", "example-beta",
                "https://example.com/beta.flatpakrepo", verbose: false)
          .and_return(true)
        expect_flatpak_install("example-beta", "org.example.SourceApp")
        expect(install_source_app("example-beta", url: "https://example.com/beta.flatpakrepo")).to be(true)
      end

      it "Tier 2: URL only (single-app remote) describes the installation when verbose" do
        allow(described_class).to receive(:get_remote_url).and_return(nil)
        allow(Homebrew::Bundle).to receive(:system).and_return(true)

        expect { install_source_app(source_url, verbose: true) }
          .to output(a_string_starting_with("Installing org.example.SourceApp Flatpak from " \
                                            "org.example.SourceApp-origin (#{source_url}). ")).to_stdout
      end
    end

    describe ".entry" do
      it "rejects a remote that is not a string" do
        expect { described_class.entry("org.example.App", remote: 1) }
          .to raise_error(RuntimeError, "options[:remote](1) should be a String object")
      end

      it "rejects a URL alongside a remote that is already a URL" do
        options = { remote: "https://example.com/repo/", url: "https://example.com/other/" }

        expect { described_class.entry("org.example.App", options) }
          .to raise_error(RuntimeError, "url: parameter cannot be used when remote: is already a URL")
      end
    end

    context "when Flatpak is installed and package is not installed and URL changes" do
      include_context "when Flatpak is installed and package is not installed"

      let(:remote) { "org.example.SourceApp-origin" }

      let(:url) { "https://example.com/beta-repo/" }

      it "Tier 2: URL only (single-app remote) replaces single-app remote", :aggregate_failures do
        allow(described_class).to receive(:get_remote_url).with(anything, remote).and_return("https://old.url/repo/")

        [
          ["remote-delete", "--system", "--force", remote],
          ["remote-add", "--if-not-exists", "--system", "--no-gpg-verify", remote, url],
          ["install", "-y", "--system", remote, "org.example.SourceApp"],
        ].each do |args|
          expect(Homebrew::Bundle).to receive(:system).with("flatpak", *args, verbose: false).and_return(true)
        end

        expect(described_class.install!("org.example.SourceApp", remote: url)).to be(true)
      end
    end

    context "when Flatpak is installed and package is not installed with a URL-only single-app remote" do
      include_context "when Flatpak is installed and package is not installed"

      before do
        allow(described_class).to receive(:command_output)
          .with("flatpak", args: ["list", "--app", "--columns=application,origin"])
          .and_return("org.example.App\texample-origin\n")
      end

      it "installs directly from the .flatpakref", :aggregate_failures do
        expect(Homebrew::Bundle).to \
          receive(:system).with("flatpak", "install", "-y", "--system",
                                "https://example.com/app.flatpakref", verbose: false)
                          .and_return(true)

        expect(described_class.install!("org.example.App", remote: "https://example.com/app.flatpakref")).to be(true)
      end
    end

    describe ".generate_single_app_remote_name" do
      it "generates name with -origin suffix" do
        expect(described_class.generate_single_app_remote_name("org.example.SourceApp"))
          .to eq("org.example.SourceApp-origin")
      end

      it "handles various app ID formats" do
        expect(described_class.generate_single_app_remote_name("com.example.App"))
          .to eq("com.example.App-origin")
      end
    end
  end
end
