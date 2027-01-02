# typed: strict
# frozen_string_literal: true

RSpec.describe "prof/vernier_fork_guard.rb", :integration_test, type: :system do
  # Forks and then replaces a process that preloaded the guard, as `brew prof --vernier` does.
  sig { params(collector_state: String).returns(String) }
  def fork_and_exec(collector_state)
    ruby_script(
      TEST_FIXTURE_DIR/"scripts/vernier_fork_guard.rb", collector_state,
      env: { "RUBYLIB" => Gem::Specification.find_by_name("sorbet-runtime").full_require_paths.join(File::PATH_SEPARATOR) }
    ).first
  end

  it "stops a running collector to fork, restarts it in the parent only and stops it before `exec`" do
    expect(fork_and_exec("running")).to eq <<~EOS
      child's collector: started, stopped
      parent's collector: started, stopped, started
      profile written
      replaced
    EOS
  end

  it "leaves a paused collector alone" do
    expect(fork_and_exec("paused")).to eq("child's collector: \nparent's collector: \nreplaced\n")
  end

  it "forks and replaces the process as usual when Vernier is not loaded" do
    expect(fork_and_exec("unloaded")).to eq <<~EOS
      child's collector: Vernier is not loaded
      parent's collector: Vernier is not loaded
      replaced
    EOS
  end
end
