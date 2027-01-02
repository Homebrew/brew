# typed: true
# frozen_string_literal: true

require "diagnostic"

RSpec.describe OS::Mac::Diagnostic::Checks, :needs_macos do
  subject(:checks) { Homebrew::Diagnostic::Checks.new }

  let(:volumes) { instance_double(OS::Mac::Diagnostic::Volumes) }

  before { allow(OS::Mac::Diagnostic::Volumes).to receive(:new).and_return(volumes) }

  describe "#check_outdated_management_launcher" do
    let(:launcher) { HOMEBREW_TEMP/"management-launcher" }
    let(:header) { "#!/bin/bash -p\n# Homebrew management launcher\n" }

    before do
      stub_const("HOMEBREW_MACOS_ARM_DEFAULT_PREFIX", HOMEBREW_PREFIX.to_s)
      stub_const("OS::Mac::Diagnostic::Checks::MANAGEMENT_LAUNCHER", launcher)
      stub_const("OS::Mac::Diagnostic::Checks::MANAGEMENT_LAUNCHER_VERSION", 2)
    end

    it "suggests the standalone installer for unversioned and older launchers" do
      ["", "# Version: 1\n"].each do |version|
        launcher.write("#{header}#{version}uid=501\nowner=alice\n")
        expect(checks.check_outdated_management_launcher.to_s).to match(
          %r{outdated.*trusted.*sudo \./package/scripts/install-launcher USER.*reinstall the latest Homebrew}m,
        )
      end
    end

    it "ignores unrelated files and current or newer launchers" do
      ["unrelated", "#{header}# Version: 2\n", "#{header}# Version: 3\n"].each do |contents|
        launcher.write(contents)
        expect(checks.check_outdated_management_launcher).to be_nil
      end
    end

    it "does not require a launcher" do
      expect(checks.check_outdated_management_launcher).to be_nil
    end

    it "ignores unreadable files" do
      launcher.write(header)
      allow(launcher).to receive(:binread).and_raise(Errno::EACCES)
      expect(checks.check_outdated_management_launcher).to be_nil
    end

    it "does not follow symlinks" do
      target = HOMEBREW_TEMP/"target"
      target.write(header)
      launcher.make_symlink(target)
      expect(checks.check_outdated_management_launcher).to be_nil
    end

    it "ignores a launcher for a different prefix" do
      stub_const("HOMEBREW_MACOS_ARM_DEFAULT_PREFIX", "/other")
      launcher.write(header)
      expect(checks.check_outdated_management_launcher).to be_nil
    end
  end

  describe "#check_filesystem_case_sensitive" do
    it "reports the volume of a directory without an upper case variant" do
      stub_const("HOMEBREW_TEMP", instance_double(Pathname, exist?: true, to_s: "/case-sensitive/tmp"))
      allow(volumes).to receive(:get_mounts).and_return(["/Volumes/CaseSensitive"])

      expect(checks.check_filesystem_case_sensitive&.text).to eq <<~EOS
        The filesystem on /Volumes/CaseSensitive appears to be case-sensitive.
        The default macOS filesystem is case-insensitive. Please report any apparent problems.
      EOS
    end
  end

  describe "#check_for_multiple_volumes" do
    before { HOMEBREW_CELLAR.mkpath }

    it "reports a Cellar and temporary directory on different volumes" do
      allow(volumes).to receive(:index_of).and_return(0, 1)

      expect(checks.check_for_multiple_volumes).to have_attributes(
        text: start_with("Your Cellar and TEMP directories are on different volumes."),
        tier: 2,
      )
    end

    it "accepts a Cellar and temporary directory on the same volume" do
      allow(volumes).to receive(:index_of).and_return(0, 0)

      expect(checks.check_for_multiple_volumes).to be_nil
    end

    it "is silent when the temporary directory cannot be created" do
      allow(volumes).to receive(:index_of).and_return(0)
      allow(Dir).to receive(:mktmpdir).with("doctor", HOMEBREW_TEMP).and_raise(Errno::EACCES)

      expect(checks.check_for_multiple_volumes).to be_nil
    end
  end
end
