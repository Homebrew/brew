# typed: strict
# frozen_string_literal: true

RSpec.describe "debrew/irb.rb", :integration_test, type: :system do
  it "runs an IRB session within the given binding and returns when the session ends", :aggregate_failures do
    env = { "HOMEBREW_TEST_TMPDIR" => TEST_TMPDIR }

    stdout, stderr, status = ruby_script(TEST_FIXTURE_DIR/"scripts/irb_within_binding.rb", "session subject", env:,
                                         stdin: "puts name.upcase\n")

    expect(stdout).to match(/^SESSION SUBJECT\n.*^Left IRB\.\n\z/m)
    expect([stderr, status.success?]).to eq(["", true])
  end
end
