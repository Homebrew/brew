# typed: strict
# frozen_string_literal: true

require "formula"
require "utils/executable"

RSpec.describe Utils::Executable do
  describe ".ensure!" do
    it "installs the formula that provides a missing executable" do
      executable = HOMEBREW_PREFIX/"opt/homebrew-test-formula/bin/homebrew-test-executable"
      formula = instance_double(Formula)
      allow(Formula).to receive(:[]).with("homebrew-test-formula").and_return(formula)
      allow(formula).to receive(:ensure_installed!)
        .with(reason: "for testing", latest: true, executable: "homebrew-test-executable")
        .and_return(executable)

      expect(described_class.ensure!("homebrew-test-executable", "homebrew-test-formula",
                                     reason: "for testing", latest: true)).to eq(executable)
    end
  end
end
