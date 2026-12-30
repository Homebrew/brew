# typed: strict
# frozen_string_literal: true

RSpec.describe "utils/rubocop.rb", :integration_test, type: :system do
  sig { params(args: String, script: Pathname).returns([String, String, T.nilable(Integer)]) }
  def rubocop(*args, script: HOMEBREW_LIBRARY_PATH/"utils/rubocop.rb")
    stdout, stderr, status = ruby_script(script, *args, env: { "XDG_CACHE_HOME" => (HOMEBREW_CACHE/"style").to_s })
    [stdout, stderr, status.exitstatus]
  end

  sig { returns(Pathname) }
  def without_rubydex_load_path = TEST_FIXTURE_DIR/"scripts/rubocop_without_rubydex_load_path.rb"

  it "passes its arguments to RuboCop and exits with its status" do
    expect(rubocop("--no-such-option")).to match(["", /invalid option: --no-such-option/, 2])
  end

  it "makes RuboCop treat a given tap root as its working directory" do
    tap = mktmpdir
    (tap/"Formula").mkpath
    (tap/"Formula/foo.rb").write("")

    stdout, = rubocop("--tap-root", tap.to_s, "--force-default-config", "--list-target-files",
                      (tap/"Formula/foo.rb").to_s)

    expect(stdout).to eq("Formula/foo.rb\n")
  end

  it "activates the installed Rubydex gem when it is not on the load path" do
    stdout, _, exitstatus = rubocop("-V", script: without_rubydex_load_path)

    expect([stdout, exitstatus]).to match([/\+Rubydex/, 0])
  end

  it "runs RuboCop without Rubydex when the gem is not installed" do
    stdout, _, exitstatus = rubocop("--uninstalled", "-V", script: without_rubydex_load_path)

    expect([stdout.include?("+Rubydex"), stdout, exitstatus]).to match([false, /\A\d+\.\d+\.\d+ \(using Parser/, 0])
  end
end
