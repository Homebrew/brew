# typed: strict
# frozen_string_literal: true

require "cmd/services"
require "cmd/shared_examples/args_parse"

RSpec.describe Homebrew::Cmd::Services do
  it_behaves_like "parseable arguments"

  it "places optional sudo before brew in the usage banner" do
    expect(described_class.parser.generate_help_text(remaining_args: ["start"]))
      .to start_with("Usage: [sudo] brew services start (formula|--all) [--file=path]")
  end

  it "sets canonical subcommand names", :aggregate_failures do
    expect(described_class.new([]).args.subcommand).to eq("list")
    expect(described_class.new(%w[i testball]).args.subcommand).to eq("info")
  end

  it "rejects file-only options for info" do
    expect { described_class.new(%w[info testball --file=/tmp/service.plist]) }
      .to raise_error(UsageError, /`info` subcommand does not accept the `--file` flag/)
  end

  test_each_hash({
    "start"   => "Start all services and register them to launch at login (or boot).",
    "stop"    => "Stop all services and unregister them from launching at login (or boot), " \
                 "unless `--keep` is specified.",
    "run"     => "Run all services as your own user without registering them at login.",
    "restart" => "Restart all services.",
    "kill"    => "Stop all services immediately but keep them registered to launch at login (or boot).",
    "info"    => "List all managed services.",
  }) do |subcommand, description|
    it "describes --all for #{subcommand}" do
      options = described_class.parser.processed_options_for_subcommand(subcommand)
      visible_options = options.filter_map { |_, long, text, hidden| [long, text] unless hidden }
      expect(visible_options.to_h["--all"]).to eq(description)
    end
  end

  it "allows controlling services", :integration_test, :needs_daemon_manager do
    expect { brew "services", "list" }
      .to not_to_output.to_stderr
      .and not_to_output.to_stdout
      .and be_a_success
  end
end
