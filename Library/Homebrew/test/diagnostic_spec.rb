# typed: strict
# frozen_string_literal: true

require "diagnostic"
require "install"

RSpec.describe Homebrew::Diagnostic do
  before do
    allow(described_class).to receive(:support_tiers).and_return([])
  end

  describe ".report_support_tier" do
    before do
      checks = instance_double(Homebrew::Diagnostic::Checks,
                               supported_configuration_checks: ["check_access_directories"],
                               check_access_directories:       [
                                 Homebrew::Diagnostic::Finding.new("First warning", tier: 2),
                                 Homebrew::Diagnostic::Finding.new("Second warning", tier: 3),
                               ])
      allow(Homebrew::Diagnostic::Checks).to receive(:new).and_return(checks)
    end

    sig { returns(T.nilable(String)) }
    let(:tier_message) { Homebrew::Diagnostic::Finding.support_tier_message(tier: 3)&.chomp }

    it "reports only the least supported tier after all checks" do
      expect do
        described_class.checks(:supported_configuration_checks, fatal: false)
        described_class.report_support_tier
        described_class.report_support_tier
      end.to output(<<~EOS).to_stderr
        Warning: First warning
        Warning: Second warning

        #{tier_message}
      EOS
    end
  end

  context "without repeating the tier warning" do
    sig { returns(T.nilable(String)) }
    let(:tier_message) { Homebrew::Diagnostic::Finding.support_tier_message(tier: 3)&.chomp }

    it "includes a custom compiler in the final tier" do
      expect do
        Homebrew::Install.check_cc_argv("clang")
        described_class.support_tiers << 2
        described_class.report_support_tier
      end.to output(<<~EOS).to_stderr
        Warning: You passed `--cc=clang`.

        #{tier_message}
      EOS
    end
  end

  context "without depending on brew.rb" do
    sig { returns([String, String, Process::Status]) }
    let(:command_result) do
      Open3.capture3(
        *HOMEBREW_RUBY_EXEC_ARGS,
        "-I", $LOAD_PATH.join(File::PATH_SEPARATOR),
        "-rglobal", "-rdiagnostic",
        "-e", 'Homebrew::Diagnostic.support_tiers.concat([2, 3, 2]); abort "command failed"'
      )
    end

    it "reports the final tier on exit" do
      _, stderr, status = command_result
      expect([stderr.scan(/^This is a Tier \d configuration:/), status.exitstatus])
        .to eq([["This is a Tier 3 configuration:"], 1])
    end
  end

  context "with a multi-line warning" do
    before do
      checks = instance_double(Homebrew::Diagnostic::Checks,
                               preinstall_checks:        ["check_access_directories"],
                               build_error_checks:       ["check_access_directories"],
                               check_access_directories: [
                                 Homebrew::Diagnostic::Finding.new("First line\nSecond line"),
                               ])
      allow(Homebrew::Diagnostic::Checks).to receive(:new).and_return(checks)
    end

    it "separates the warning from later output with a blank line" do
      expect { described_class.checks(:preinstall_checks, fatal: false) }
        .to output("Warning: First line\nSecond line\n\n").to_stderr
    end

    it "adds no blank line after the final checks of a failed build" do
      expect { described_class.checks(:build_error_checks, fatal: false) }
        .to output("Warning: First line\nSecond line\n").to_stderr
    end
  end

  describe "::formula_build_finding" do
    it "reports a formula that is also deprecated as disabled" do
      formula = instance_double(Formula, name: "testball", head?: false, deprecated?: true, disabled?: true)

      expect(described_class.formula_build_finding(formula)&.text).to eq("testball's formula is disabled.")
    end
  end
end
