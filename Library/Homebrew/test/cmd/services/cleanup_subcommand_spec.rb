# typed: strict
# frozen_string_literal: true

require "services/subcommand/cleanup"
require "services/system"
require "services/cli"

RSpec.describe Homebrew::Cmd::Services::CleanupSubcommand do
  describe "#run" do
    it "root - prints on empty cleanup", :aggregate_failures do
      expect(Homebrew::Services::System).to receive(:root?).once.and_return(true)
      expect(Homebrew::Services::Cli).to receive(:kill_orphaned_services).once.and_return([])
      expect(Homebrew::Services::Cli).to receive(:remove_unused_service_files).once.and_return([])

      expect { described_class.new(Homebrew::CLI::Args.new).run }
        .to output("No unused system services or service files found.\n").to_stdout
    end

    it "user - prints on empty cleanup", :aggregate_failures do
      expect(Homebrew::Services::System).to receive(:root?).once.and_return(false)
      expect(Homebrew::Services::Cli).to receive(:kill_orphaned_services).once.and_return([])
      expect(Homebrew::Services::Cli).to receive(:remove_unused_service_files).once.and_return([])

      expect { described_class.new(Homebrew::CLI::Args.new).run }
        .to output("No unused user services or service files found.\n").to_stdout
    end

    it "prints nothing on cleanup", :aggregate_failures do
      expect(Homebrew::Services::System).not_to receive(:root?)
      expect(Homebrew::Services::Cli).to receive(:kill_orphaned_services).once.and_return(["a"])
      expect(Homebrew::Services::Cli).to receive(:remove_unused_service_files).once.and_return(["b"])

      expect { described_class.new(Homebrew::CLI::Args.new).run }
        .not_to output("No unused user services or service files found.\n").to_stdout
    end
  end
end
