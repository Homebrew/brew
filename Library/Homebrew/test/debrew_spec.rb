# typed: strict
# frozen_string_literal: true

require "debrew"

RSpec.describe Debrew do
  sig { returns(RuntimeError) }
  let(:error) { RuntimeError.new("debugged failure") }

  sig { params(answers: String).void }
  def answer_menu_with(*answers)
    allow($stdin).to receive(:gets).and_return(*answers.map { |answer| "#{answer}\n" }, nil)
  end

  # Keeps `raise` out of the blocks below, where Sorbet would treat the code after it as unreachable.
  sig { params(exception: Exception).void }
  def fail_with(exception) = raise(exception)

  sig { returns(Regexp) }
  def menu_for_an_ignorable_error
    /^RuntimeError: debugged failure\n1\. raise\n2\. ignore\n3\. backtrace\n4\. irb\n5\. shell\nChoose an action: /
  end

  describe Debrew::Formula do
    sig { returns(T::Array[Symbol]) }
    let(:debugged_phases) { [] }

    sig { returns(Formula) }
    def debugged_formula
      record_debugged_phase = ->(phase) { debugged_phases << phase if Debrew.active? }
      formula("debugged") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/debugged-1.0"

        [:install, :fetch, :patch, :test].each do |phase|
          define_method(phase) { record_debugged_phase.call(phase) }
        end
      end.extend(described_class)
    end

    it "runs each phase of a formula in a debugging session", :aggregate_failures do
      formula = debugged_formula
      [:install, :fetch, :patch, :test].each { |phase| formula.public_send(phase) }

      expect(debugged_phases).to eq([:install, :fetch, :patch, :test])
      expect(Debrew).not_to be_active
    end
  end

  describe Debrew::Menu do
    sig { returns(T::Array[Symbol]) }
    let(:chosen) { [] }

    sig { void }
    def choose
      described_class.choose do |menu|
        menu.prompt = "Choose: "
        [:backtrace, :break, :shell].each { |name| menu.choice(name) { chosen << name } }
      end
    end

    it "runs the choice with the number that was entered", :aggregate_failures do
      answer_menu_with "2"

      expect { choose }.to output("1. backtrace\n2. break\n3. shell\nChoose: ").to_stdout
      expect(chosen).to eq([:break])
    end

    it "runs the only choice whose name starts with what was entered", :aggregate_failures do
      answer_menu_with "s"

      expect { choose }.to output("1. backtrace\n2. break\n3. shell\nChoose: ").to_stdout
      expect(chosen).to eq([:shell])
    end

    it "asks again until what was entered identifies one choice", :aggregate_failures do
      answer_menu_with "b", "unknown", "4", "ba"
      menu = "1. backtrace\n2. break\n3. shell\nChoose: "

      expect { choose }
        .to output("#{menu}Multiple options match: backtrace break\n#{menu}No such option\n#{menu}#{menu}").to_stdout
      expect(chosen).to eq([:backtrace])
    end

    it "exits when there is no more input", :aggregate_failures do
      answer_menu_with

      expect { choose }.to raise_error(SystemExit).and output("1. backtrace\n2. break\n3. shell\nChoose: ").to_stdout
      expect(chosen).to be_empty
    end
  end

  describe "::debug" do
    it "raises the error when no debugging session is active" do
      expect { described_class.debug(error) }.to raise_error(error).and not_to_output.to_stdout
    end
  end

  describe "::debrew" do
    it "continues after an error that the user ignores", :aggregate_failures do
      answer_menu_with "ignore"

      expect do
        result = described_class.debrew do
          fail_with(error)
          :continued
        end
        expect(result).to eq(:continued)
      end.to output(menu_for_an_ignorable_error).to_stdout
      expect(described_class).not_to be_active
    end

    it "raises an error that the user does not ignore", :aggregate_failures do
      answer_menu_with "raise"

      expect { described_class.debrew { fail_with(error) } }
        .to raise_error(error)
        .and output(menu_for_an_ignorable_error).to_stdout
      expect(described_class).not_to be_active
    end

    it "prints the backtrace of the error and shows the menu again" do
      answer_menu_with "backtrace", "ignore"

      expect { described_class.debrew { fail_with(error) } }
        .to output(/Choose an action: .*\n#{Regexp.escape(__FILE__)}:\d+:in .*\n1\. raise\n.*Choose an action: \z/m)
        .to_stdout
    end

    it "opens a shell and shows the menu again", :aggregate_failures do
      answer_menu_with "shell", "ignore"
      expect(Utils::Shell).to receive(:interactive)

      expect { described_class.debrew { fail_with(error) } }
        .to output(/Choose an action: When you exit this shell, you will return to the menu\.\n1\. raise\n/).to_stdout
    end

    it "debugs an error only once" do
      answer_menu_with "ignore"

      expect do
        described_class.debrew do
          fail_with(error)
          fail_with(error)
        end
      end.to raise_error(error).and output(/\A[^\n]+\n#{menu_for_an_ignorable_error.source}\z/).to_stdout
    end

    it "exits without a menu when the debugged code exits" do
      expect { described_class.debrew { fail_with(SystemExit.new) } }
        .to raise_error(SystemExit)
        .and not_to_output.to_stdout
    end

    it "starts an IRB session where the error was raised and then continues", :aggregate_failures,
       :integration_test do
      irb_announcement = "Choose an action: When you exit this IRB session, execution will continue.\n"
      env = { "HOMEBREW_TEST_TMPDIR" => TEST_TMPDIR }

      stdout, stderr, status =
        ruby_script(TEST_FIXTURE_DIR/"scripts/debrew_session.rb", "irb", env:, stdin: "puts name.upcase\n")

      expect(stdout).to match(/^#{Regexp.escape(irb_announcement)}.*^TESTBALL\n.*^Continued after the error\.\n\z/m)
      expect([stderr, status.success?]).to eq(["", true])
    end
  end
end
