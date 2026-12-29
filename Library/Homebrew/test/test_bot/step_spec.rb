# typed: true
# frozen_string_literal: true

require "test_bot"

RSpec.describe Homebrew::TestBot::Step do
  subject(:step) { described_class.new(command, env:, verbose:) }

  let(:command) { ["brew", "config"] }
  let(:env) { {} }
  let(:verbose) { false }
  let(:repository) { CoreTap.instance.path }
  let(:testball_path) do
    write_test_file(repository/"Formula/testball.rb", <<~RUBY)
      class Testball < Formula
        url "https://brew.sh/testball-1.0.tar.gz"

        def install; end
      end
    RUBY
  end

  describe "#run" do
    test_each([RuntimeError.new("cask installation failed"), SystemExit.new(1)]) do |error|
      it "records an in-process #{error.class} before exiting with --fail-fast" do
        expect { step.run(fail_fast: true) { raise error } }
          .to raise_error(SystemExit).and change { [step.status, step.output] }.to([:failed, error.message])
      end
    end

    it "runs the command" do
      expect(step).to receive(:system_command)
        .with("brew", args: ["config"], env:, print_stderr: verbose, print_stdout: verbose)
        .and_return(instance_double(SystemCommand::Result, success?: true, merged_output: ""))
      step.run
    end

    it "replaces invalid bytes in the recorded output" do
      ENV.delete("GITHUB_ACTIONS")

      step.run { raise "caf\xE9" }

      expect(step.output).to eq("caf\uFFFD")
    end

    context "when a step with named formulae fails on GitHub Actions" do
      before do
        ENV["GITHUB_ACTIONS"] = "true"
        allow(Homebrew::TestBot).to receive(:runner_os_title_with_arch).and_return("TestOS")
        testball_path
      end

      it "annotates the formula with the failure before exiting with --fail-fast" do
        step = described_class.new(%w[brew install], named_args: "testball", env:, verbose:, repository:)

        expect { step.run(fail_fast: true) { raise "error: it broke" } }.to raise_error(SystemExit).and output(
          a_string_ending_with(<<~EOS),
            ::group::Truncated install testball output
            ::error file=Formula/testball.rb,line=4,title=`brew install testball` failed on TestOS!::error: it broke
            ::endgroup::
          EOS
        ).to_stdout
      end

      it "does not annotate a formula it cannot locate" do
        step = described_class.new(%w[brew install], named_args: "unavailable", env:, verbose:)

        expect { step.run { raise "error: it broke" } }.not_to output(/::error/).to_stdout
      end
    end
  end

  describe "#output?" do
    it "is true once a step has recorded output" do
      expect { step.run { raise "failure" } }.to change(step, :output?).from(false).to(true)
    end
  end

  describe "#puts_github_actions_annotation" do
    def puts_annotation(step) = step.puts_github_actions_annotation("message", "Title", "Formula/testball.rb", 4)

    it "prints nothing outside GitHub Actions" do
      ENV.delete("GITHUB_ACTIONS")

      expect { puts_annotation(step) }.not_to output.to_stdout
    end

    context "when on GitHub Actions" do
      before { ENV["GITHUB_ACTIONS"] = "true" }

      it "prints a notice for a passed step" do
        step.run(dry_run: true)

        expect { puts_annotation(step) }
          .to output("::notice file=Formula/testball.rb,line=4,title=Title::message\n").to_stdout
      end

      it "prints a warning for an ignored failure" do
        step = described_class.new(command, env:, verbose:, ignore_failures: true)
        step.run { raise "failure" }

        expect { puts_annotation(step) }
          .to output("::warning file=Formula/testball.rb,line=4,title=Title::message\n").to_stdout
      end

      it "prints an error for a failed step" do
        step.run { raise "failure" }

        expect { puts_annotation(step) }
          .to output("::error file=Formula/testball.rb,line=4,title=Title::message\n").to_stdout
      end
    end
  end

  describe "#annotation_location" do
    before { testball_path }

    it "points at the formula method named after the subcommand" do
      step = described_class.new(%w[brew install], env:, verbose:)

      expect(step.annotation_location("testball")).to eq([testball_path.to_s, 4])
    end

    it "points at the formula file when the formula does not define the subcommand" do
      step = described_class.new(%w[brew audit], env:, verbose:)

      expect(step.annotation_location("testball")).to eq([testball_path.to_s, nil])
    end

    it "falls back to a matching file in the repository for an unavailable formula" do
      repository = mktmpdir
      cask_path = write_test_file(repository/"Casks/unavailable.rb", "")
      step = described_class.new(command, env:, verbose:, repository:)

      expect(step.annotation_location("unavailable")).to eq([cask_path.to_s, nil])
    end

    it "has no location for an unavailable formula without a repository" do
      expect(step.annotation_location("unavailable")).to eq([nil, nil])
    end
  end

  describe "#truncate_output" do
    it "keeps the context lines before the first error and everything after it" do
      output = "one\ntwo\nthree\nError: it broke\nfour\n"

      expect(step.truncate_output(output, max_kb: 4, context_lines: 2)).to eq("two\nthree\nError: it broke\nfour\n")
    end

    it "treats CMake errors as errors but not GitHub Actions error annotations" do
      output = "one\n::error file=foo.rb::error: annotated\ntwo\nCMake Error at CMakeLists.txt\nthree\n"

      expect(step.truncate_output(output, max_kb: 4, context_lines: 1))
        .to eq("two\nCMake Error at CMakeLists.txt\nthree\n")
    end

    it "keeps only the last lines of output without an error that exceeds the limit" do
      last_line = "#{"b" * 3000}\n"

      expect(step.truncate_output("#{"a" * 3000}\n#{last_line}", max_kb: 4, context_lines: 5)).to eq(last_line)
    end

    it "keeps all the output without an error that fits the limit in kilobytes" do
      output = "first line\nsecond line\n"

      expect(step.truncate_output(output, max_kb: 4, context_lines: 5)).to eq(output)
    end
  end
end
