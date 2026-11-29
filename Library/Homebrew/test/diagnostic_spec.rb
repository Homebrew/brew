# typed: strict
# frozen_string_literal: true

require "diagnostic"
require "install"

RSpec.describe Homebrew::Diagnostic do
  before do
    allow(described_class).to receive(:support_tiers).and_return([])
  end

  it "reports only the least supported tier after all checks" do
    checks = instance_double(Homebrew::Diagnostic::Checks,
                             supported_configuration_checks: ["check_access_directories"],
                             check_access_directories:       [
                               Homebrew::Diagnostic::Finding.new("First warning", tier: 2),
                               Homebrew::Diagnostic::Finding.new("Second warning", tier: 3),
                             ])
    allow(Homebrew::Diagnostic::Checks).to receive(:new).and_return(checks)

    tier_message = Homebrew::Diagnostic::Finding.support_tier_message(tier: 3)&.chomp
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

  it "includes a custom compiler in the final tier without repeating the tier warning" do
    tier_message = Homebrew::Diagnostic::Finding.support_tier_message(tier: 3)&.chomp
    expect do
      Homebrew::Install.check_cc_argv("clang")
      described_class.support_tiers << 2
      described_class.report_support_tier
    end.to output(<<~EOS).to_stderr
      Warning: You passed `--cc=clang`.

      #{tier_message}
    EOS
  end

  it "reports the final tier on exit without depending on brew.rb" do
    _, stderr, status = Open3.capture3(
      *HOMEBREW_RUBY_EXEC_ARGS,
      "-I", $LOAD_PATH.join(File::PATH_SEPARATOR),
      "-rglobal", "-rdiagnostic",
      "-e", 'Homebrew::Diagnostic.support_tiers.concat([2, 3, 2]); abort "command failed"'
    )

    expect([stderr.scan(/^This is a Tier \d configuration:/), status.exitstatus])
      .to eq([["This is a Tier 3 configuration:"], 1])
  end

  context "with a multi-line warning" do
    before do
      checks = instance_double(Homebrew::Diagnostic::Checks,
                               preinstall_checks:        ["check_access_directories"],
                               check_access_directories: [
                                 Homebrew::Diagnostic::Finding.new("First line\nSecond line"),
                               ])
      allow(Homebrew::Diagnostic::Checks).to receive(:new).and_return(checks)
    end

    it "separates the warning from later output with a blank line" do
      expect { described_class.checks(:preinstall_checks, fatal: false) }
        .to output("Warning: First line\nSecond line\n\n").to_stderr
    end

    it "separates the warning from the tier message with one blank line" do
      tier_message = Homebrew::Diagnostic::Finding.support_tier_message(tier: 3)&.chomp
      expect do
        described_class.checks(:preinstall_checks, fatal: false)
        described_class.support_tiers << 3
        described_class.report_support_tier
      end.to output("Warning: First line\nSecond line\n\n#{tier_message}\n").to_stderr
    end
  end

  describe "::formula_build_finding" do
    it "reports a formula that is also deprecated as disabled" do
      formula = instance_double(Formula, name: "testball", head?: false, deprecated?: true, disabled?: true)

      expect(described_class.formula_build_finding(formula)&.text).to eq("testball's formula is disabled.")
    end
  end
end
