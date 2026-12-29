# typed: strict
# frozen_string_literal: true

RSpec.describe "utils/ruby_sh/ruby_gem_version.rb", :integration_test, type: :system do
  it "prints the Ruby version used for gem directories" do
    stdout, stderr, status = ruby_script(HOMEBREW_LIBRARY_PATH/"utils/ruby_sh/ruby_gem_version.rb")

    expect([stdout, stderr, status.success?]).to eq(["#{RbConfig::CONFIG.fetch("ruby_version")}\n", "", true])
  end
end
