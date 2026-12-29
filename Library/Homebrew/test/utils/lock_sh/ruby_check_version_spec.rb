# typed: strict
# frozen_string_literal: true

RSpec.describe "utils/lock_sh/ruby_check_version.rb", :integration_test, type: :system do
  sig { params(version: String).returns(T.nilable(T::Boolean)) }
  def newer_than?(version)
    ruby_script(HOMEBREW_LIBRARY_PATH/"utils/lock_sh/ruby_check_version.rb", version).last.success?
  end

  it "succeeds only when the running Ruby is newer than the given version" do
    expect([newer_than?("1.8.7"), newer_than?(RUBY_VERSION), newer_than?("9.9.9")]).to eq([true, false, false])
  end
end
