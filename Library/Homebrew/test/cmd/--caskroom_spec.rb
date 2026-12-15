# typed: strict
# frozen_string_literal: true

require "cmd/--caskroom"
require "cmd/shared_examples/args_parse"

RSpec.describe Homebrew::Cmd::Caskroom do
  it_behaves_like "parseable arguments"

  sig { params(expected: T.any(String, Regexp), name: T.nilable(String)).void }
  def expect_caskroom_path(expected, name = nil)
    env = {}
    if name
      env["HOMEBREW_BREW_SH"] = test_prefix_brew_sh
      env["HOMEBREW_TEMP"] = HOMEBREW_TEMP.to_s
    end
    expect { brew_sh "--caskroom", *Array(name), env }
      .to output(expected).to_stdout.and not_to_output.to_stderr.and be_a_success
  end

  it "prints Homebrew's Caskroom and a Cask's Caskroom", :aggregate_failures, :cask, :integration_test do
    expect_caskroom_path("#{ENV.fetch("HOMEBREW_PREFIX")}/Caskroom\n")
    expect_caskroom_path("#{HOMEBREW_PREFIX}/Caskroom/basic-cask\n", "basic-cask")
  end

  it "prints the Caskroom for Casks" do
    cmd = described_class.new(%w[local-transmission local-caffeine])
    allow(cmd.args.named).to receive(:to_casks).and_return([
      instance_double(Cask::Cask, token: "local-transmission"),
      instance_double(Cask::Cask, token: "local-caffeine"),
    ])

    expect { cmd.run }.to output("#{HOMEBREW_PREFIX}/Caskroom/local-transmission\n" \
                                 "#{HOMEBREW_PREFIX}/Caskroom/local-caffeine\n").to_stdout
      .and not_to_output.to_stderr
  end
end
