# typed: strict
# frozen_string_literal: true

require "cmd/services"

RSpec.describe Homebrew::Cmd::Services::InfoSubcommand do
  before do
    allow($stdout).to receive(:tty?).and_return(false)
  end

  describe "#run" do
    it "fails with empty list" do
      expect do
        described_class.new(Homebrew::Cmd::Services.new(%w[info testball]).args,
                            targets: []).run
      end.to raise_error UsageError,
                         "Invalid usage: Formula(e) missing, please provide a formula name or use `--all`."
    end

    it "succeeds with items" do
      out = "service ()\nRunning: true\nLoaded: true\nSchedulable: false\n"
      formula_wrapper = instance_double(Homebrew::Services::FormulaWrapper, to_hash: {
        name:        "service",
        user:        "user",
        status:      :started,
        file:        "/dev/null",
        running:     true,
        loaded:      true,
        schedulable: false,
      })
      expect do
        described_class.new(Homebrew::Cmd::Services.new(%w[info testball]).args, targets: [formula_wrapper]).run
      end.to output(out).to_stdout
    end

    context "with items and JSON output" do
      sig { returns(T::Hash[Symbol, T.any(String, Symbol, T::Boolean)]) }
      let(:test_formula) do
        {
          name:        "service",
          user:        "user",
          status:      :started,
          file:        "/dev/null",
          running:     true,
          loaded:      true,
          schedulable: false,
        }
      end

      it "succeeds" do
        formula_wrapper = instance_double(Homebrew::Services::FormulaWrapper, to_hash: test_formula)
        expect do
          described_class.new(Homebrew::Cmd::Services.new(%w[info testball --json]).args,
                              targets: [formula_wrapper]).run
        end.to output("#{JSON.pretty_generate([test_formula])}\n").to_stdout
      end
    end
  end

  describe "#output" do
    it "returns minimal output" do
      out = "service ()\nRunning: true\n"
      out += "Loaded: true\nSchedulable: false\n"
      formula = {
        name:        "service",
        user:        "user",
        status:      :started,
        file:        "/dev/null",
        running:     true,
        loaded:      true,
        schedulable: false,
      }
      expect(described_class.output(formula, verbose: false)).to eq(out)
    end

    it "returns normal output" do
      out = "service ()\nRunning: true\n"
      out += "Loaded: true\nSchedulable: false\n"
      out += "User: user\nPID: 42\n"
      formula = {
        name:        "service",
        user:        "user",
        status:      :started,
        file:        "/dev/null",
        running:     true,
        loaded:      true,
        schedulable: false,
        pid:         42,
      }
      expect(described_class.output(formula, verbose: false)).to eq(out)
    end

    it "returns verbose output" do
      out = <<~EOS
        service ()
        Running: true
        Loaded: true
        Schedulable: false
        User: user
        PID: 42
        File: /dev/null true
        Registered at login: true
        Command: /bin/command
        Working directory: /working/dir
        Root directory: /root/dir
        Log: /log/dir
        Error log: /log/dir/error
        Interval: 3600s
        Cron: 5 * * * *
      EOS
      formula = {
        name:           "service",
        user:           "user",
        status:         :started,
        file:           "/dev/null",
        registered:     true,
        running:        true,
        loaded:         true,
        schedulable:    false,
        pid:            42,
        command:        "/bin/command",
        working_dir:    "/working/dir",
        root_dir:       "/root/dir",
        log_path:       "/log/dir",
        error_log_path: "/log/dir/error",
        interval:       3600,
        cron:           "5 * * * *",
      }
      expect(described_class.output(formula, verbose: true)).to eq(out)
    end
  end
end
