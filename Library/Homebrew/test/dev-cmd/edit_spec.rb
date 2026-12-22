# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/edit"

RSpec.describe Homebrew::DevCmd::Edit do
  it_behaves_like "parseable arguments"

  context "with a formula and a cask path" do
    before do
      HOMEBREW_REPOSITORY.cd { system "git", "init" }

      setup_test_formula "testball"
    end

    it "opens the formula and prints the cask's path", :aggregate_failures, :cask, :integration_test do
      expect { brew "edit", "testball", "HOMEBREW_EDITOR" => "/bin/cat", "HOMEBREW_NO_ENV_HINTS" => "1" }
        .to output(/# something here/).to_stdout.and not_to_output.to_stderr.and be_a_success
      expect { brew "edit", "--print-path", "--cask", "local-caffeine" }
        .to output("#{CoreCaskTap.instance.cask_dir}/local-caffeine.rb\n").to_stdout
        .and not_to_output.to_stderr.and be_a_success
    end
  end

  it "names the missing canonical tap in a linked worktree" do
    (HOMEBREW_REPOSITORY/".git").write("gitdir: #{mktmpdir}\n")

    allow(CoreTap.instance).to receive(:installed?).and_return(true)
    allow(CoreCaskTap.instance).to receive(:installed?).and_return(true)

    expect { described_class.new(["someuser/sometap"]).run }
      .to raise_error(TapUnavailableError, %r{No available tap someuser/sometap\.})
  end

  context "with an untapped core repository" do
    before do
      (HOMEBREW_REPOSITORY/".git").mkpath

      allow(CoreTap.instance).to receive(:installed?).and_return(false)

      require "api"
      allow(Homebrew::API).to receive(:formula_name?).with("testball").and_return(true)
      allow(Homebrew::API::Formula).to receive(:all_formulae).and_return("testball" => {})
      allow(Utils::Editor).to receive(:open)
      allow(CoreTap.instance).to receive(:install).with(force: true) do
        allow(CoreTap.instance).to receive(:installed?).and_return(true)
        CoreTap.instance.clear_cache

        write_test_file(CoreTap.instance.path/"Formula"/"testball.rb", <<~RUBY)
          class Testball < Formula
            url "https://brew.sh/testball-1.0"
          end
        RUBY
      end
    end

    it "auto-taps core when editing an API-known formula without the tap installed" do
      expect(CoreTap.instance).to receive(:install).with(force: true).once
      described_class.new(["testball"]).run
    end
  end
end
