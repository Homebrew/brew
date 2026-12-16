# typed: strict
# frozen_string_literal: true

require "cmd/services"

RSpec.describe Homebrew::Cmd::Services::RestartSubcommand do
  describe "#run" do
    it "fails with empty list" do
      expect do
        described_class.new(Homebrew::Cmd::Services.new(%w[restart testball]).args,
                            targets: []).run
      end.to raise_error UsageError,
                         "Invalid usage: Formula(e) missing, please provide a formula name or use `--all`."
    end

    sig { params(loaded: T::Boolean, file: T.nilable(T::Boolean)).void }
    def restart_service(loaded:, file: nil)
      service = instance_double(Homebrew::Services::FormulaWrapper, service_name: "name", loaded?: loaded)
      allow(service).to receive(:service_file_present?).and_return(file) unless file.nil?
      described_class.new(Homebrew::Cmd::Services.new(%w[restart testball]).args, targets: [service]).run
    end

    it "starts if services are not loaded", :aggregate_failures do
      expect(Homebrew::Services::Cli).not_to receive(:run)
      expect(Homebrew::Services::Cli).not_to receive(:stop)
      expect(Homebrew::Services::Cli).to receive(:start).once
      expect { restart_service(loaded: false) }.not_to raise_error
    end

    it "starts if services are loaded with file", :aggregate_failures do
      expect(Homebrew::Services::Cli).not_to receive(:run)
      expect(Homebrew::Services::Cli).to receive(:start).once
      expect(Homebrew::Services::Cli).to receive(:stop).once
      expect { restart_service(loaded: true, file: true) }.not_to raise_error
    end

    it "runs if services are loaded without file", :aggregate_failures do
      expect(Homebrew::Services::Cli).not_to receive(:start)
      expect(Homebrew::Services::Cli).to receive(:run).once
      expect(Homebrew::Services::Cli).to receive(:stop).once
      expect { restart_service(loaded: true, file: false) }.not_to raise_error
    end
  end
end
