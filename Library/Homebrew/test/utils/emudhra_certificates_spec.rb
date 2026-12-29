# typed: strict
# frozen_string_literal: true

RSpec.describe "utils/emudhra_certificates.rb", :integration_test, :needs_macos, type: :system do
  it "refuses to run without sudo" do
    skip "Would change the system certificate bundle when run as root." if Process.euid.zero?

    stdout, stderr, status = ruby_script(HOMEBREW_LIBRARY_PATH/"utils/emudhra_certificates.rb")

    expect([stdout, stderr, status.exitstatus]).to eq(["", "Error: Run this script with sudo.\n", 1])
  end
end
