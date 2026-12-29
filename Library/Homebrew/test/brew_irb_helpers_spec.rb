# typed: strict
# frozen_string_literal: true

RSpec.describe "brew_irb_helpers.rb", :cask, :integration_test, type: :system do
  it "loads formulae and casks from their names as strings and symbols", :aggregate_failures do
    setup_test_formula "testball"
    env = { "HOMEBREW_NO_INSTALL_FROM_API" => "1", "HOMEBREW_TEST_TMPDIR" => TEST_TMPDIR }

    stdout, stderr, status = ruby_script(TEST_FIXTURE_DIR/"scripts/brew_irb_helpers.rb",
                                         "testball", "local-caffeine", "/custom/appdir", env:)

    expect(stdout).to eq("testball\n0.1\nlocal-caffeine\n/custom/appdir\n")
    expect([stderr, status.success?]).to eq(["", true])
  end
end
