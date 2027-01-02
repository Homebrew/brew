# typed: strict
# frozen_string_literal: true

require "cask/cask"
require "cask/ci/check"

RSpec.describe Cask::CI::Check do
  sig { returns(Cask::CI::Check::Snapshot) }
  let(:empty_snapshot) do
    {
      installed_apps:       [],
      installed_kexts:      [],
      installed_pkgs:       [],
      installed_launchjobs: [],
      loaded_launchjobs:    [],
    }
  end

  sig { returns(Cask::Cask) }
  def cask
    Cask::Cask.new("cask-ci-test")
  end

  it "returns no errors for an unchanged snapshot" do
    expect(described_class.errors(empty_snapshot, empty_snapshot, cask:)).to be_empty
  end

  it "reports applications left installed" do
    after = empty_snapshot.merge(installed_apps: ["/Applications/Cask CI Test.app"])

    expect(described_class.errors(empty_snapshot, after, cask:).first)
      .to include("Some applications are still installed", "/Applications/Cask CI Test.app")
  end

  it "reports launch jobs left installed" do
    after = empty_snapshot.merge(installed_launchjobs: ["com.example.cask-ci-test"])

    expect(described_class.errors(empty_snapshot, after, cask:).first)
      .to include("Some launch jobs are still installed", "com.example.cask-ci-test")
  end

  it "ignores known Apple and Google running jobs" do
    after = empty_snapshot.merge(
      loaded_launchjobs: [
        "application.com.apple.helpviewer.123",
        "application.com.apple.mail.123",
        "application.com.apple.MobileSMS.123",
        "application.com.apple.Music.123",
        "application.com.apple.Safari.123",
        "application.com.apple.TextEdit.123",
        "application.com.google.GoogleUpdater.123",
      ],
    )

    expect(described_class.errors(empty_snapshot, after, cask:)).to be_empty
  end

  it "ignores Firefox opened by non-Firefox casks" do
    after = empty_snapshot.merge(loaded_launchjobs: ["application.org.mozilla.firefox.123"])

    expect(described_class.errors(empty_snapshot, after, cask:)).to be_empty
  end

  it "honours quit wildcard directives" do
    cask = Cask::Cask.new("cask-ci-test") do
      uninstall quit: "com.example.*"
    end
    after = empty_snapshot.merge(loaded_launchjobs: ["application.com.example.CaskCi.123"])

    expect(described_class.errors(empty_snapshot, after, cask:)).to be_empty
  end

  it "honours unanchored case-sensitive launchctl directives" do
    cask = Cask::Cask.new("cask-ci-test") do
      uninstall launchctl: "com.example.*"
    end
    after = empty_snapshot.merge(loaded_launchjobs: ["prefix.com.example.service.suffix"])

    expect(described_class.errors(empty_snapshot, after, cask:)).to be_empty
  end

  it "anchors quit directives and ignores case" do
    ids = ["com.Example.CaskCi", "prefix.com.example.caskci"]

    expect(described_class.reject_matching(ids, "com.example.*")).to eq(["prefix.com.example.caskci"])
  end

  it "supports unanchored case-sensitive matching" do
    ids = ["prefix.com.example.service.suffix", "prefix.com.Example.service.suffix"]

    expect(described_class.reject_matching(ids, "com.example.*", anchored: false, ignore_case: false))
      .to eq(["prefix.com.Example.service.suffix"])
  end

  describe "::all" do
    sig { returns(Pathname) }
    let(:system_root) { mktmpdir }

    # The checks read fixed system locations, so point those at a temporary directory instead.
    sig { params(path: String).returns(Pathname) }
    def system_directory(path)
      directory = system_root/path.delete_prefix("/")
      directory.mkpath
      allow(described_class).to receive(:Pathname).with(path).and_return(directory)
      directory
    end

    sig { params(executable: String, stdout: String, options: T::Boolean).void }
    def stub_output(executable, stdout, **options)
      allow(described_class).to receive(:system_command!)
        .with(executable, hash_including(options))
        .and_return(instance_double(SystemCommand::Result, stdout:))
    end

    sig { params(identifier: String).returns(String) }
    def kextstat_line(identifier)
      format("%<index>5d %<refs>4d %<address>-18s %<size>-10s %<wired>-10s %<identifier>s (1.0)\n",
             index: 164, refs: 0, address: "0xffffff7f83b9c000", size: "0x6000", wired: "0x6000", identifier:)
    end

    before do
      allow(Dir).to receive(:[]).and_return([])
      allow(described_class).to receive(:Pathname).and_call_original
      ["/var/db/receipts", "/Library/LaunchAgents", "/Library/LaunchDaemons"].each { |path| system_directory(path) }
      stub_output("/usr/sbin/kextstat", "")
      stub_output("/bin/launchctl", "PID\tStatus\tLabel\n")
    end

    it "lists apps up to five directories below the Applications folders" do
      app = "/Applications/Suite/Tools/Extras/Helpers/Cask CI Test.app"
      allow(Dir).to receive(:[]).with("/Applications/*/*/*/*/*.app").and_return([app])

      expect(described_class.all.fetch(:installed_apps)).to eq([app])
    end

    it "lists kernel extensions that are not Apple's" do
      stub_output("/usr/sbin/kextstat", kextstat_line("com.apple.kpi.bsd") + kextstat_line("com.example.driver"))

      expect(described_class.all.fetch(:installed_kexts)).to eq(["com.example.driver"])
    end

    it "raises on kextstat output that has no identifier" do
      stub_output("/usr/sbin/kextstat", "Unexpected\n")

      expect { described_class.all }.to raise_error(RuntimeError, "Unexpected kextstat output: Unexpected\n")
    end

    it "lists package receipts other than those of Google's updater" do
      receipts = system_directory("/var/db/receipts")
      FileUtils.touch %w[com.example.pkg.plist com.example.pkg.bom com.google.Keystone.plist].map { receipts/it }

      expect(described_class.all.fetch(:installed_pkgs)).to eq(["com.example.pkg"])
    end

    it "lists installed launch jobs with any label that differs from the file name" do
      launch_daemons = system_directory("/Library/LaunchDaemons")
      { "com.example.same" => "com.example.same", "com.example.renamed" => "com.example.other" }.each do |name, label|
        FileUtils.touch launch_daemons/"#{name}.plist"
        allow(described_class).to receive(:system_command)
          .with("plutil", args: ["-convert", "xml1", "-o", "-", "--", launch_daemons/"#{name}.plist"], sudo: true)
          .and_return(instance_double(SystemCommand::Result, success?: true, plist: { "Label" => label }))
      end
      FileUtils.touch [launch_daemons/"com.google.keystone.daemon.plist", launch_daemons/"notes.txt"]

      expect(described_class.all.fetch(:installed_launchjobs))
        .to contain_exactly("com.example.same", "com.example.renamed (com.example.other)")
    end

    it "lists launch jobs by file name when their property list cannot be read" do
      FileUtils.touch system_directory("/Library/LaunchAgents")/"com.example.unreadable.plist"
      allow(described_class).to receive(:system_command)
        .and_return(instance_double(SystemCommand::Result, success?: false))

      expect(described_class.all.fetch(:installed_launchjobs)).to eq(["com.example.unreadable"])
    end

    it "lists loaded user and system launch jobs other than Apple's and Google's" do
      stub_output("/bin/launchctl", <<~EOS, sudo: false)
        PID\tStatus\tLabel
        123\t0\tcom.example.agent
        -\t0\tcom.apple.Safari
        -\t0\tcom.google.keystone.agent
      EOS
      stub_output("/bin/launchctl", "PID\tStatus\tLabel\n1\t0\tcom.example.daemon\n", sudo: true)

      expect(described_class.all.fetch(:loaded_launchjobs)).to eq(%w[com.example.agent com.example.daemon])
    end
  end
end
