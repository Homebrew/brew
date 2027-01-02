# typed: strict
# frozen_string_literal: true

RSpec.describe "standalone/init.rb", :integration_test, type: :system do
  sig { params(env: T::Hash[String, T.nilable(String)]).returns([String, String, Process::Status]) }
  def load_init(env)
    ruby_script(TEST_FIXTURE_DIR/"scripts/standalone_init.rb",
                env: { "HOMEBREW_DEVELOPER" => nil, "HOMEBREW_SKIP_INITIAL_GEM_INSTALL" => nil, **env })
  end

  it "assumes gems are vendored when no Ruby version is required, e.g. under RuboCop" do
    stdout, = load_init("HOMEBREW_REQUIRED_RUBY_VERSION" => nil)

    expect(JSON.parse(stdout).fetch("skip_initial_gem_install")).to be_nil
  end

  it "refuses to run under a Ruby older than the required one" do
    _, stderr, status = load_init("HOMEBREW_REQUIRED_RUBY_VERSION" => "99.0")

    expect([status.success?, stderr])
      .to match([false, /Homebrew must be run under Ruby 99\.0! You're running #{Regexp.escape(RUBY_VERSION)}\./o])
  end

  it "enables every category of Ruby warning for developers", :aggregate_failures do
    expect(JSON.parse(load_init("HOMEBREW_DEVELOPER" => "1").first).fetch("warnings"))
      .to match_array(Warning.categories.map(&:to_s))
    expect(JSON.parse(load_init({}).first).fetch("warnings")).not_to include("performance")
  end
end
