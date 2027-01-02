# typed: strict
# frozen_string_literal: true

RSpec.describe T, :integration_test do
  describe "::assert_type!" do
    it "returns its value in a process without the Sorbet runtime" do
      stdout, = ruby_script(TEST_FIXTURE_DIR/"scripts/sorbet_without_runtime.rb",
                            env: { "HOMEBREW_SORBET_RUNTIME" => nil })

      expect(stdout).to eq("unchecked\n")
    end
  end
end
