# typed: true
# frozen_string_literal: true

require "bundle"
require "bundle/dsl"
require "bundle/shared_examples/inventory"
require "bundle/extensions/winget"
require "bundle/skipper"

RSpec.describe Homebrew::Bundle::Winget do
  def write_executable(name, script)
    executable = mktmpdir/name
    executable.write "#!/bin/sh\n#{script}\n"
    executable.chmod 0755
    executable
  end

  describe "upgrades" do
    let(:entry) { described_class.entry("Example App", id: "Example.App", source: "msstore") }

    before do
      allow(Homebrew::Bundle::Skipper).to receive(:skip?).and_return(false)
      allow(described_class).to receive_messages(package_manager_executable: Pathname("winget.exe"),
                                                 app_installed?: true, package_outdated?: true,
                                                 apps: [], installed_app_records: [])
    end

    it "reports the name of an app that needs upgrading" do
      expect(described_class.check([entry])).to eq(["WinGet Package Example App needs to be upgraded."])
    end

    it "schedules upgrades by source and ID" do
      expect(described_class).to receive(:package_outdated?).with("Example.App", source: "msstore").and_return(true)
      described_class.preinstall!(entry.name, id: "Example.App", source: "msstore")
    end

    it "does not check for upgrades with no_upgrade" do
      expect(described_class).not_to receive(:package_outdated?)
      described_class.check([entry], no_upgrade: true)
      described_class.preinstall!(entry.name, id: "Example.App", source: "msstore", no_upgrade: true)
    end

    it "uses the native upgrade command" do
      expect(described_class).to receive(:run_install_command)
        .with(Pathname("winget.exe"), ["upgrade", "--id", "Example.App", "--exact", "--source", "msstore",
                                       "--accept-source-agreements", "--accept-package-agreements",
                                       "--disable-interactivity"], verbose: false, elevated: false).and_return([true,
                                                                                                                ""])
      described_class.install!(entry.name, id: "Example.App", source: "msstore")
    end
  end

  describe ".package_outdated?" do
    before do
      allow(described_class).to receive(:prepare_inventory_command)
        .with(Pathname("winget.exe"), args: ["list", "--id", "Example.App", "--exact", "--source", "msstore",
                                             "--upgrade-available", "--accept-source-agreements",
                                             "--disable-interactivity", "--nowarn"])
        .and_return([Pathname("powershell.exe"), "query\n"])
      allow(described_class).to receive_messages(package_manager_executable: Pathname("winget.exe"),
                                                 run_inventory_script:       output)
    end

    let(:output) do
      <<~EOS
        Nom          ID           Version Disponible
        --------------------------------------------
        Example App  Example.App  1.0     1.1
      EOS
    end

    it "detects a filtered upgrade without relying on English column names" do
      expect(described_class.package_outdated?("Example.App", source: "msstore")).to be(true)
    end

    context "without upgrades" do
      let(:output) { "No installed package found matching input criteria.\n" }

      it "reports that the app is current" do
        expect(described_class.package_outdated?("Example.App", source: "msstore")).to be(false)
      end
    end

    it "handles only the exact no-applications native status" do
      expect(described_class).to receive(:run_inventory_script)
        .with(Pathname("powershell.exe"), "query\nif ($nativeCode -eq 2316632084) { exit 0 }\n")
        .and_return(output)
      described_class.package_outdated?("Example.App", source: "msstore")
    end
  end

  describe "checked Windows bridge" do
    let(:powershell) { mktmpdir/"powershell.exe" }
    let(:export_file) { mktmpdir/"export.json" }
    let(:inventory_output) { '{"Sources":[{"Packages":[{"PackageIdentifier":"Example.App"}]}]}' }
    let(:inventory_records) { Array.new(Homebrew::Bundle::Winget::SOURCES.length, "Example.App") }

    def write_inventory(output: "", status: 0)
      powershell.write <<~SH
        #!/bin/sh
        printf '%s' #{output.shellescape} > "$EXAMPLE_WINGET_EXPORT"
        printf '%s\\n' 'Name          Id           Version' \\
                       '----------------------------------' \\
                       'Example café  Example.App  1.0'
        printf '%s\\n' 'native inventory diagnostic' >&2
        exit #{status}
      SH
      powershell.chmod 0755
    end

    before do
      described_class.reset!
      ENV["EXAMPLE_WINGET_EXPORT"] = export_file.to_s
      write_inventory(output: inventory_output)
      allow(described_class).to receive(:package_manager_executable).and_return(Pathname("C:/WinGet/winget.exe"))
      allow(described_class).to receive(:which).and_call_original
      allow(described_class).to receive(:which).with("powershell.exe", ORIGINAL_PATHS).and_return(powershell)
      allow(described_class).to receive(:inventory_windows_path).and_call_original
      allow(described_class).to receive(:inventory_windows_path).with(export_file.to_s).and_return("C:/export.json")
      allow(Tempfile).to receive(:create).with(["brew-bundle-winget", ".json"])
                                         .and_yield(instance_double(File, path: export_file.to_s))
    end

    after do
      described_class.reset!
    end

    it_behaves_like "a failed inventory dump"

    it "reads Unicode app names from each configured source" do
      expect(described_class.apps.map { |app| [app.name, app.source] })
        .to eq([["Example café", "winget"], ["Example café", "msstore"]])
    end

    it "does not cache a failed bridge and retries without reset", :aggregate_failures do
      write_inventory(output: inventory_output, status: 1)
      expect { described_class.apps }.to raise_error(ErrorDuringExecution)
      write_inventory(output: inventory_output)
      expect(described_class.apps.map(&:id)).to eq(inventory_records)
    end

    test_each_hash({ "missing" => Errno::ENOENT, "malformed" => RuntimeError }) do |export, error|
      it "retries after a successful command produces a #{export} export" do
        if export == "missing"
          powershell.write "#!/bin/sh\nrm -f \"$EXAMPLE_WINGET_EXPORT\"\n"
        else
          write_inventory(output: "not json")
        end

        aggregate_failures do
          expect { described_class.apps }.to raise_error(error)
          write_inventory(output: inventory_output)
          expect(described_class.apps.map(&:id)).to eq(inventory_records)
        end
      end
    end

    it "rejects an unavailable PowerShell executable" do
      powershell.unlink

      expect { described_class.apps }.to raise_error(RuntimeError, /requires Windows PowerShell 5.1/)
    end

    it "skips name listing for empty exports", :aggregate_failures do
      write_inventory(output: '{"Sources":[]}')
      expect(described_class).not_to receive(:listed_app_names)
      expect(described_class.apps).to eq([])
    end

    it "caches successful empty exports" do
      write_inventory(output: '{"Sources":[]}')
      described_class.apps
      write_inventory(status: 1)
      expect(described_class.apps).to eq([])
    end

    it "does not cache a partially completed pair of sources", :aggregate_failures do
      allow(described_class).to receive(:listed_app_names).and_return({})
      allow(described_class).to receive(:exported_apps).and_call_original
      allow(described_class).to receive(:exported_apps).with(anything, source: "msstore")
                                                       .and_raise("second source unavailable")
      expect { described_class.apps }.to raise_error(/second source unavailable/)
      allow(described_class).to receive(:exported_apps).with(anything, source: "msstore").and_return([])
      expect(described_class.apps.map(&:id)).to eq(["Example.App"])
    end

    it "uses checked PowerShell execution and preserves quoted literal arguments" do
      expect(SystemCommand).to receive(:run!).with(
        powershell,
        args:         ["-NoProfile", "-NonInteractive", "-Command",
                       a_string_including("'Example''s ‘‘café’’ ‚‚‛‛; $(value)'", "$LASTEXITCODE = $null")],
        print_stderr: false,
      ).and_return(instance_double(SystemCommand::Result, stdout: ""))
      described_class.listed_app_names(Pathname("C:/WinGet/winget.exe"), source: "Example's ‘café’ ‚‛; $(value)")
    end
  end

  describe "strict inventory path conversion" do
    test_each_hash({ "exit 2"               => /exited with 2/,
                     "printf relative/path" => /Invalid Windows path/ }) do |command, error|
      it "rejects unsuccessful or nonabsolute conversion: #{command}" do
        converter = mktmpdir/"wslpath"
        converter.write "#!/bin/sh\n#{command}\n"
        converter.chmod 0755
        allow(described_class).to receive(:which).with("wslpath", ORIGINAL_PATHS).and_return(converter)

        expect do
          described_class.exported_apps(Pathname("C:/WinGet/winget.exe"), source: "winget")
        end.to raise_error(error)
      end
    end

    context "with a converter that returns a Windows path" do
      let(:export_file) { mktmpdir/"export.json" }
      let(:script_log) { mktmpdir/"script.ps1" }

      before do
        converter = write_executable("wslpath", %q([ "$1" = "-w" ] && printf '%s\n' 'C:\Temp\export.json'))
        powershell = write_executable("powershell.exe", <<~SH)
          printf '%s' "$4" > "#{script_log}"
          printf '%s' '{"Sources":[{"Packages":[{"PackageIdentifier":"Example.App"}]}]}' > "#{export_file}"
        SH
        allow(described_class).to receive(:which).with("wslpath", ORIGINAL_PATHS).and_return(converter)
        allow(described_class).to receive(:which).with("powershell.exe", ORIGINAL_PATHS).and_return(powershell)
        allow(Tempfile).to receive(:create).with(["brew-bundle-winget", ".json"])
                                           .and_yield(instance_double(File, path: export_file.to_s))
      end

      it "exports to the converted path of the temporary file", :aggregate_failures do
        apps = described_class.exported_apps(Pathname("C:/WinGet/winget.exe"), source: "winget")

        expect(apps.map(&:id)).to eq(["Example.App"])
        expect(script_log.read).to include("'--output' 'C:\\Temp\\export.json'")
      end
    end

    it "runs WinGet from a UNC path without converting it" do
      powershell = write_executable("powershell.exe", "")
      allow(described_class).to receive(:which).with("powershell.exe", ORIGINAL_PATHS).and_return(powershell)

      expect(SystemCommand).to receive(:run!).with(
        powershell,
        args:         ["-NoProfile", "-NonInteractive", "-Command",
                       a_string_including("& '\\\\server\\share\\winget.exe' 'list'")],
        print_stderr: false,
      ).and_return(instance_double(SystemCommand::Result, stdout: ""))
      described_class.listed_app_names(Pathname("\\\\server\\share\\winget.exe"), source: "winget")
    end

    it "rejects a missing converter for Linux paths" do
      allow(described_class).to receive(:which).with("wslpath", ORIGINAL_PATHS).and_return(nil)
      expect do
        described_class.exported_apps(Pathname("C:/WinGet/winget.exe"),
                                      source: "winget")
      end.to raise_error(/requires wslpath/)
    end

    it "rejects an empty converted path" do
      allow(described_class).to receive(:which).with("wslpath", ORIGINAL_PATHS).and_return(Pathname("wslpath"))
      allow(described_class).to receive(:command_output).and_return("")
      expect do
        described_class.exported_apps(Pathname("C:/WinGet/winget.exe"),
                                      source: "winget")
      end.to raise_error(/Invalid Windows path/)
    end
  end

  describe "export validation" do
    test_each(["not json", "[]", "{}", '{"Sources":[{}]}',
               '{"Sources":[{"Packages":[{"PackageIdentifier":1}]}]}']) do |output|
      it "rejects invalid export #{output}" do
        expect { described_class.parse_export(output, source: "winget") }
          .to raise_error(RuntimeError, /Invalid WinGet export/)
      end
    end
  end

  describe "checking" do
    let(:entry) do
      Homebrew::Bundle::Dsl::Entry.new(:winget, "Another Store App", id: "XP123456789ABC", source: "msstore")
    end

    before do
      allow(described_class).to receive(:package_outdated?).and_return(false)
      allow(OS).to receive(:wsl?).and_return(true)
      allow(Homebrew::Bundle::Skipper).to receive(:skip?).with(entry).and_return(false)
    end

    it "checks app installation by source and ID" do
      allow(described_class).to receive(:installed_app_records).and_return([["XP123456789ABC", "msstore"]])
      expect(described_class.check([entry])).to be_empty
    end

    it "returns app names in failure messages" do
      allow(described_class).to receive(:installed_app_records).and_return([])
      expect(described_class.check([entry])).to eql(["WinGet Package Another Store App needs to be installed."])
    end
  end

  describe "dumping" do
    subject(:dumper) { described_class }

    context "when winget is not available" do
      before do
        described_class.reset!
        allow(described_class).to receive(:package_manager_executable).and_return(nil)
      end

      it "returns an empty list and dumps an empty string" do
        expect(dumper).to have_attributes(apps: be_empty, dump: eql(""))
      end
    end

    shared_context "when winget is available" do
      before do
        described_class.reset!
        allow(described_class).to receive(:package_manager_executable).and_return(Pathname.new("winget.exe"))
        allow(described_class).to receive(:export_apps)
          .with(Pathname.new("winget.exe"), source: "winget")
          .and_return(
            [
              Homebrew::Bundle::Winget::App.new(
                id:     "Microsoft.EdgeWebView2Runtime",
                name:   "Microsoft Edge WebView2 Runtime",
                source: "winget",
              ),
              Homebrew::Bundle::Winget::App.new(
                id: "Microsoft.OneDrive", name: "Microsoft OneDrive", source: "winget",
              ),
              Homebrew::Bundle::Winget::App.new(id: "Microsoft.WSL", name: "Windows Subsystem for Linux",
                                                source: "winget"),
              Homebrew::Bundle::Winget::App.new(
                id: "Example.App", name: "Example App", source: "winget",
              ),
            ],
          )
        allow(described_class).to receive(:export_apps)
          .with(Pathname.new("winget.exe"), source: "msstore")
          .and_return(
            [
              Homebrew::Bundle::Winget::App.new(
                id: "9NBLGGH4NNS1", name: "App Installer", source: "msstore",
              ),
              Homebrew::Bundle::Winget::App.new(
                id: "XP123456789ABC", name: "Another Store App", source: "msstore",
              ),
              Homebrew::Bundle::Winget::App.new(id: "Microsoft.UI.Xaml.2.8", name: "Microsoft.UI.Xaml.2.8",
                                                source: "msstore"),
              Homebrew::Bundle::Winget::App.new(
                id: "9N0123456789", name: "Other Store App", source: "msstore",
              ),
            ],
          )
      end
    end

    context "when winget is available" do
      include_context "when winget is available"

      it "returns app details and dumps Brewfile entries", :aggregate_failures do
        expect(dumper.apps.map { |app| [app.id, app.name, app.source] }).to eql([
          ["Microsoft.EdgeWebView2Runtime", "Microsoft Edge WebView2 Runtime", "winget"],
          ["Microsoft.OneDrive", "Microsoft OneDrive", "winget"],
          ["Microsoft.WSL", "Windows Subsystem for Linux", "winget"],
          ["Example.App", "Example App", "winget"],
          ["9NBLGGH4NNS1", "App Installer", "msstore"],
          ["XP123456789ABC", "Another Store App", "msstore"],
          ["Microsoft.UI.Xaml.2.8", "Microsoft.UI.Xaml.2.8", "msstore"],
          ["9N0123456789", "Other Store App", "msstore"],
        ])

        expect(dumper.dump).to eql(<<~BREWFILE.strip)
          winget "Example App", id: "Example.App"
          winget "Another Store App", id: "XP123456789ABC", source: "msstore"
          winget "Other Store App", id: "9N0123456789", source: "msstore"
        BREWFILE
      end

      it "counts internal packages as installed without dumping them", :aggregate_failures do
        expect(dumper.installed_packages.map(&:id)).to include("Microsoft.OneDrive", "Example.App")
        expect(dumper.packages.map(&:id)).not_to include("Microsoft.OneDrive")
      end

      it "records the ID and source of every installed app" do
        expect(dumper.installed_app_records)
          .to include(["Microsoft.OneDrive", "winget"], ["Example.App", "winget"], ["XP123456789ABC", "msstore"])
      end

      it "parses human-readable names from winget list output" do
        output = <<~EOS
          \r   - \r
          Name          Id                Version
          ---------------------------------------
          Example App   Example.App       2.10.91.91
          Other App     XP987654321ABC    1.0.9188
        EOS

        expect(described_class.parse_list_names(output)).to eql(
          "example.app"    => "Example App",
          "xp987654321abc" => "Other App",
        )
      end

      it "parses indented winget list output" do
        output = "    Name       Id                Version\n    " \
                 "------------------------------------\n    " \
                 "Long Name  Example.App       1.0\n"

        expect(described_class.parse_list_names(output)).to eql(
          "example.app" => "Long Name",
        )
      end
    end

    context "when winget is available with exported IDs" do
      include_context "when winget is available"

      let!(:winget) { Pathname.new("winget.exe") }

      before do
        allow(described_class).to receive(:export_apps).and_call_original
        allow(described_class).to receive(:exported_apps).with(winget, source: "winget").and_return([
          Homebrew::Bundle::Winget::App.new(id: "Example.App", name: "Example.App", source: "winget"),
          Homebrew::Bundle::Winget::App.new(id: "Unknown.Package", name: "Unknown.Package", source: "winget"),
        ])
        allow(described_class).to receive(:prepare_inventory_command)
          .with(winget, args: ["list", "--source", "winget", "--accept-source-agreements", "--disable-interactivity",
                               "--nowarn"])
          .and_return([Pathname("powershell.exe"), "list script"])
      end

      it "resolves their source before dumping" do
        allow(described_class).to receive(:run_inventory_script).with(Pathname("powershell.exe"), "list script")
                                                                .and_return(<<~EOS)
                                                                  Name                                       Id                                          Version
                                                                  -----------------------------------------------------------------------------------------------
                                                                  Example App                                Example.App                                 2.10.91.91
                                                                EOS

        expect(described_class.export_apps(winget, source: "winget").map { |app| [app.id, app.name] })
          .to eql([["Example.App", "Example App"], ["Unknown.Package", "Unknown.Package"]])
      end
    end

    context "when winget is not in PATH with the default Windows app location" do
      before do
        allow(OS).to receive(:wsl?).and_return(true)
        allow(described_class).to receive(:which).with("winget.exe", ORIGINAL_PATHS).and_return(nil)
      end

      it "finds winget", :aggregate_failures do
        winget = Pathname.new("/mnt/c/Users/BrewTest/AppData/Local/Microsoft/WindowsApps/winget.exe")
        expect(winget).to receive(:executable?).and_return(true)
        allow(described_class).to receive(:windows_apps_executables).and_return([winget])

        expect(described_class.package_manager_executable)
          .to eq(Pathname.new("/mnt/c/Users/BrewTest/AppData/Local/Microsoft/WindowsApps/winget.exe"))
      end
    end

    context "when winget is not in PATH with default Windows app paths" do
      before do
        allow(described_class).to receive(:windows_local_appdata).and_return(nil)
        allow(ENV).to receive(:fetch).and_call_original
        allow(ENV).to receive(:fetch).with("LOCALAPPDATA", nil).and_return("C:\\Users\\BrewTest\\AppData\\Local")
      end

      it "converts the paths for WSL" do
        allow(ENV).to receive(:fetch).with("USERPROFILE", nil).and_return(nil)

        expect(described_class.windows_apps_executables)
          .to eq([Pathname.new("/mnt/c/Users/BrewTest/AppData/Local/Microsoft/WindowsApps/winget.exe")])
      end
    end
  end

  describe "Windows app paths without Windows environment variables" do
    before do
      ENV.delete("LOCALAPPDATA")
      ENV.delete("USERPROFILE")
    end

    it "asks cmd.exe for the local application data directory" do
      cmd = write_executable(
        "cmd.exe", %q([ "$*" = "/d /c echo %LOCALAPPDATA%" ] && printf '%s\r\n' 'C:\Users\BrewTest\AppData\Local')
      )
      allow(described_class).to receive(:which).with("cmd.exe", ORIGINAL_PATHS).and_return(cmd)

      expect(described_class.windows_apps_executables)
        .to eq([Pathname.new("/mnt/c/Users/BrewTest/AppData/Local/Microsoft/WindowsApps/winget.exe")])
    end

    it "finds no paths when cmd.exe cannot be run" do
      allow(described_class).to receive(:which).with("cmd.exe", ORIGINAL_PATHS).and_return(mktmpdir/"cmd.exe")

      expect(described_class.windows_apps_executables).to eq([])
    end
  end

  describe ".windows_export_path" do
    def stub_wslpath(wslpath)
      allow(described_class).to receive(:which).with("wslpath", ORIGINAL_PATHS).and_return(wslpath)
    end

    it "keeps the path when wslpath is unavailable" do
      stub_wslpath(nil)

      expect(described_class.windows_export_path("/mnt/c/WinGet/winget.exe")).to eq("/mnt/c/WinGet/winget.exe")
    end

    it "keeps the path when wslpath fails" do
      stub_wslpath(write_executable("wslpath", "exit 1"))

      expect(described_class.windows_export_path("/mnt/c/WinGet/winget.exe")).to eq("/mnt/c/WinGet/winget.exe")
    end
  end

  describe ".run_install_command" do
    let(:args) { ["install", "--id", "Example's.App"] }

    it "returns WinGet's combined output and whether it succeeded", :aggregate_failures do
      winget = write_executable("winget.exe", 'echo "Installing $3"; echo "progress" >&2')
      failing_winget = write_executable("winget.exe", 'echo "No package found"; exit 1')

      expect(described_class.run_install_command(winget, args, verbose: false, elevated: false))
        .to eq([true, "Installing Example's.App\nprogress\n"])
      expect(described_class.run_install_command(failing_winget, args, verbose: false, elevated: false))
        .to eq([false, "No package found\n"])
    end

    it "prints WinGet's output as it arrives only when verbose", :aggregate_failures do
      winget = write_executable("winget.exe", 'echo "Installing $3"')

      expect { described_class.run_install_command(winget, args, verbose: true, elevated: false) }
        .to output("Installing Example's.App\n").to_stdout
      expect { described_class.run_install_command(winget, args, verbose: false, elevated: false) }
        .not_to output.to_stdout
    end

    context "with PowerShell and wslpath available" do
      let(:powershell) { write_executable("powershell.exe", "") }
      let(:winget) { Pathname("/mnt/c/WinGet/winget.exe") }

      before do
        wslpath = write_executable(
          "wslpath", %q([ "$*" = "-w /mnt/c/WinGet/winget.exe" ] && printf '%s\n' 'C:\WinGet\winget.exe')
        )
        allow(described_class).to receive(:which).with("powershell.exe", ORIGINAL_PATHS).and_return(powershell)
        allow(described_class).to receive(:which).with("wslpath", ORIGINAL_PATHS).and_return(wslpath)
      end

      it "starts an elevated WinGet process with its Windows path and quoted arguments", :aggregate_failures do
        expect(Homebrew::Bundle).to receive(:system).with(
          powershell, "-NoProfile", "-Command",
          a_string_including("FilePath = 'C:\\WinGet\\winget.exe'",
                             "ArgumentList = @('install', '--id', 'Example''s.App')", "Verb = 'RunAs'"),
          verbose: false
        ).and_return(true)
        expect(described_class.run_install_command(winget, args, verbose: false, elevated: true)).to eq([true, ""])
      end
    end

    it "cannot elevate without PowerShell", :aggregate_failures do
      allow(described_class).to receive(:which).with("powershell.exe", ORIGINAL_PATHS)
                                               .and_return(mktmpdir/"powershell.exe")

      expect(Homebrew::Bundle).not_to receive(:system)
      expect(described_class.run_install_command(Pathname("winget.exe"), args, verbose: false, elevated: true))
        .to eq([false, "powershell.exe is not available.\n"])
    end
  end

  describe "installing" do
    before do
      described_class.reset!
      allow(described_class).to receive_messages(package_outdated?:          false,
                                                 package_manager_executable: Pathname.new("winget.exe"))
    end

    def expect_install(id, source: "winget", elevated: false, result: [true, ""])
      args = ["install", "--id", id, "--exact", "--source", source, "--accept-source-agreements",
              "--accept-package-agreements", "--disable-interactivity"]
      expect(described_class).to receive(:run_install_command)
        .with(Pathname("winget.exe"), args, verbose: false, elevated:)
        .and_return(result)
    end

    context "when app is installed" do
      before do
        allow(described_class).to receive(:installed_app_records).and_return([["XP123456789ABC", "msstore"]])
      end

      it "skips", :aggregate_failures do
        expect(Homebrew::Bundle).not_to receive(:system)
        expect(described_class.preinstall!("Another Store App", id:     "XP123456789ABC",
                                                                source: "msstore")).to be(false)
      end
    end

    context "with a filtered package cache" do
      before do
        allow(described_class).to receive_messages(installed_app_records: [], export_apps: [])
        allow(described_class).to receive(:export_apps).with(Pathname("winget.exe"), source: "winget").and_return([
          Homebrew::Bundle::Winget::App.new(
            id:     "Example.App",
            name:   "Example App",
            source: "winget",
          ),
        ])
        allow(described_class).to receive(:export_apps).with(Pathname("winget.exe"), source: "msstore")
                              .and_return([])
      end

      def expect_app_install(name, id, **options)
        expect_install(id, **options)
        expect(described_class.install!(name, id:, **options)).to be(true)
      end

      it "keeps the dump filtered and sorted after installation", :aggregate_failures do
        expect(described_class.packages.map(&:name)).to eql(["Example App"])
        expect_app_install("Another App", "Example.AnotherApp")
        expect_app_install("Microsoft VCLibs", "Microsoft.VCLibs.140.00.UWPDesktop", source: "msstore")
        expect(described_class.packages.map { |app| [app.name, app.id, app.source] }).to eql([
          ["Another App", "Example.AnotherApp", "winget"],
          ["Example App", "Example.App", "winget"],
        ])
      end
    end

    context "when app is not installed" do
      before do
        allow(described_class).to receive_messages(installed_app_records: [], export_apps: [])
      end

      def expect_elevation_retry(success:)
        expect_install("Example.InteractiveApp", result: [false, "Installer failed with exit code: 1603\n"])
        expect_install("Example.InteractiveApp", elevated: true, result: [success, ""])
      end

      it "installs app using its source and ID", :aggregate_failures do
        expect_install("XP123456789ABC", source: "msstore")
        expect(described_class.preinstall!("Another Store App", id: "XP123456789ABC", source: "msstore")).to be(true)
        expect(described_class.install!("Another Store App", id: "XP123456789ABC", source: "msstore")).to be(true)
      end

      it "retries elevated when winget reports an elevation-like installer failure", :aggregate_failures do
        expect_elevation_retry(success: true)
        expect do
          expect(described_class.install!("Interactive App", id: "Example.InteractiveApp")).to be(true)
        end.to output("WinGet install for Interactive App may require Windows UAC/elevation; retrying elevated.\n")
          .to_stdout
      end

      it "suggests an elevated Windows install when the elevated retry fails", :aggregate_failures do
        expect_elevation_retry(success: false)
        expect do
          expect(described_class.install!("Interactive App", id: "Example.InteractiveApp")).to be(false)
        end.to output(<<~EOS).to_stdout
          WinGet install for Interactive App may require Windows UAC/elevation; retrying elevated.
          WinGet failed to install Interactive App (Example.InteractiveApp) from winget.
          The installer may require Windows UAC/elevation.
          Try installing it from an elevated Windows Terminal:
            winget install --id Example.InteractiveApp --exact --source winget --disable-interactivity
        EOS
      end

      it "suggests manual installation for installers that need UI", :aggregate_failures do
        expect_install("Example.InteractiveApp", result: [false, "Installer requires interactive user input\n"])
        expect do
          expect(described_class.install!("Interactive App", id: "Example.InteractiveApp")).to be(false)
        end.to output(<<~EOS).to_stdout
          WinGet failed to install Interactive App (Example.InteractiveApp) from winget.
          The installer appears to require installer UI or user input, which brew bundle does not automate.
          Install it manually from Windows:
            winget install --id Example.InteractiveApp --exact --source winget
        EOS
      end
    end

    context "when no apps have been exported" do
      before { allow(described_class).to receive(:export_apps).and_return([]) }

      after { described_class.reset! }

      it "remembers an app it has just installed", :aggregate_failures do
        expect_install("Example.NewApp")

        expect(described_class.app_installed?("Example.NewApp", source: "winget")).to be(false)
        described_class.install!("New App", id: "Example.NewApp")
        expect(described_class.app_installed?("example.newapp", source: "winget")).to be(true)
      end

      it "suggests manual installation when WinGet fails for another reason", :aggregate_failures do
        expect_install("Example.MissingApp", result: [false, "No package found matching input criteria.\n"])

        expect do
          expect(described_class.install!("Missing App", id: "Example.MissingApp")).to be(false)
        end.to output(<<~EOS).to_stdout
          WinGet failed to install Missing App (Example.MissingApp) from winget.
          Try installing it manually from Windows:
            winget install --id Example.MissingApp --exact --source winget
        EOS
      end
    end

    context "when winget is not available" do
      before do
        allow(described_class).to receive(:package_manager_executable).and_return(nil)
      end

      it "raises an error" do
        expect do
          described_class.preinstall!("Another Store App", id: "XP123456789ABC", source: "msstore")
        end.to raise_error(RuntimeError, /winget.exe is not installed/)
      end
    end
  end

  describe "cleanup" do
    before do
      described_class.reset!
      allow(described_class).to receive(:package_manager_executable).and_return(Pathname.new("winget.exe"))
      allow(described_class).to receive(:exported_apps).with(Pathname("winget.exe"), source: "winget").and_return([
        Homebrew::Bundle::Winget::App.new(
          id: "Example.App", name: "Example App", source: "winget",
        ),
      ])
      allow(described_class).to receive(:exported_apps).with(Pathname("winget.exe"), source: "msstore").and_return([
        Homebrew::Bundle::Winget::App.new(
          id: "XP987654321ABC", name: "Other App", source: "msstore",
        ),
      ])
    end

    let!(:items) do
      described_class.cleanup_items([Homebrew::Bundle::Dsl::Entry.new(:winget, "Example App",
                                                                      id: "Example.App")])
    end

    it "returns packages not in Brewfile entries by source and ID" do
      entries = [Homebrew::Bundle::Dsl::Entry.new(:winget, "Example App", id: "Example.App", source: "winget")]
      items = described_class.cleanup_items(entries)

      expect(items.map do |item|
        described_class.cleanup_item_name(item)
      end).to eql(["Other App (XP987654321ABC, msstore)"])
    end

    it "uses the default source when computing kept packages" do
      entries = [Homebrew::Bundle::Dsl::Entry.new(:winget, "Example.App", id: "Example.App", source: "winget")]
      expect(described_class.cleanup_items(entries).map do |item|
        described_class.cleanup_item_name(item)
      end)
        .to eql(["Other App (XP987654321ABC, msstore)"])
    end

    it "rejects cleanup items whose fields are not strings" do
      expect { described_class.cleanup_item_name('{"id":1,"name":"Example App","source":"winget"}') }
        .to raise_error(TypeError, 'Invalid WinGet cleanup item: {"id":1,"name":"Example App","source":"winget"}')
    end

    it "does not resolve app names during cleanup discovery" do
      expect(described_class).not_to receive(:listed_app_names)
      described_class.cleanup_items([Homebrew::Bundle::Dsl::Entry.new(:winget, "Example App", id: "Example.App")])
    end

    it "uninstalls packages by exact ID and source", :aggregate_failures do
      expect(Homebrew::Bundle).to receive(:system)
        .with(Pathname("winget.exe"), "uninstall", "--id", "XP987654321ABC", "--exact", "--source", "msstore",
              "--accept-source-agreements", "--disable-interactivity", verbose: false)
        .and_return(true)

      expect { described_class.cleanup!(items) }.to output("Uninstalled 1 winget package\n").to_stdout
    end

    context "with a failed removal" do
      let(:items) do
        described_class.cleanup_items([
          Homebrew::Bundle::Dsl::Entry.new(:winget, "Example App", id: "Example.App"),
        ])
      end

      let(:args) do
        ["uninstall", "--id", "XP987654321ABC", "--exact", "--source", "msstore",
         "--accept-source-agreements", "--disable-interactivity"]
      end
      let(:failed_removal) do
        change(Homebrew, :failed?).from(false)
                                  .to(true)
                                  .and(output(a_string_including("Other App (XP987654321ABC, msstore)")).to_stderr)
                                  .and(output("Uninstalled 0 winget packages\n").to_stdout)
      end

      before do
        Homebrew.failed = false
        ENV["PATH"] = "/usr/bin:/bin"
      end

      it "reports the app name and source without changing PATH", :aggregate_failures do
        expect(Homebrew::Bundle).to receive(:system).with(Pathname("winget.exe"), *args, verbose: false) do
          expect(ENV.fetch("PATH")).to eq("/usr/bin:/bin")
          false
        end
        expect { described_class.cleanup!(items) }.to failed_removal
      end
    end
  end
end
