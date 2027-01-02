# typed: true
# frozen_string_literal: true

require "diagnostic"

RSpec.describe OS::Mac::Diagnostic::Checks, :needs_macos do
  subject(:checks) { Homebrew::Diagnostic::Checks.new }

  describe "#check_cask_software_versions" do
    let(:csrutil) { "/usr/bin/csrutil" }

    before do
      allow(MacOS).to receive(:full_version).and_return(MacOSVersion.new("15.1"))
      allow(File).to receive(:executable?).and_call_original
    end

    it "shows the macOS version and the System Integrity Protection status" do
      allow(File).to receive(:executable?).with(csrutil).and_return(true)
      allow(Open3).to receive(:capture2).with(csrutil, "status").and_return(
        ["System Integrity Protection status: enabled.\n", instance_double(Process::Status)],
      )

      expect { checks.check_cask_software_versions }.to output(/==> macOS\n15\.1\n==> SIP\nEnabled\n/).to_stdout
    end

    it "shows that the System Integrity Protection status is unavailable without csrutil" do
      allow(File).to receive(:executable?).with(csrutil).and_return(false)

      expect { checks.check_cask_software_versions }.to output(%r{==> SIP\nN/A\n}).to_stdout
    end
  end

  describe "#check_cask_quarantine_support" do
    before do
      allow(MacOS::CLT).to receive(:installation_then_reinstall_instructions)
        .and_return("Reinstall the Command Line Tools.")
    end

    test_each_hash({
      no_swift:               "there's no available version of `swift` on this system.",
      swift_unexpected_error: "Swift returned an unexpected error:\nwhoopsie\n",
    }) do |status, reason|
      it "explains #{status} without a remediation" do
        allow(Cask::Quarantine).to receive(:check_quarantine_support).and_return([status, "whoopsie"])

        expect(checks.check_cask_quarantine_support).to have_attributes(
          text:        "No Cask quarantine support available: #{reason}",
          remediation: nil,
        )
      end
    end

    test_each_hash({
      swift_broken_clt:         "Swift is not working due to missing Command Line Tools.",
      swift_compilation_failed: <<~EOS,
        Swift compilation failed.
        This is usually due to a broken or incompatible Command Line Tools installation.
      EOS
      swift_runtime_error:      <<~EOS,
        Swift runtime error.
        Your Command Line Tools installation may be broken or incomplete.
      EOS
      swift_not_executable:     <<~EOS,
        Swift is not executable.
        Your Command Line Tools installation may be incomplete.
      EOS
    }) do |status, reason|
      it "suggests reinstalling the Command Line Tools for #{status}" do
        allow(Cask::Quarantine).to receive(:check_quarantine_support).and_return([status, nil])

        expect(checks.check_cask_quarantine_support).to have_attributes(
          text:        "No Cask quarantine support available: #{reason}",
          remediation: have_attributes(text: "Reinstall the Command Line Tools."),
        )
      end
    end
  end
end
