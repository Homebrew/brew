# typed: strict
# frozen_string_literal: true

RSpec.describe "utils/emudhra_certificates.rb", type: :system do
  it "refuses to run without sudo" do
    stub_const("RUBY_PLATFORM", "arm64-darwin")
    allow(Process).to receive(:euid).and_return(501)

    expect { load (HOMEBREW_LIBRARY_PATH/"utils/emudhra_certificates.rb").to_s }
      .to raise_error(SystemExit)
      .and output("Error: Run this script with sudo.\n").to_stderr
  end
end
