# typed: strict
# frozen_string_literal: true

require "io/console"
require "pty"

RSpec.describe Tty do
  describe "::strip_ansi" do
    it "removes ANSI escape codes from a string" do
      expect(described_class.strip_ansi("\033[36;7mhello\033[0m")).to eq("hello")
    end

    it "removes terminal control strings, C1 controls, bells, and carriage returns" do
      string = [
        "\e[31mred\e[0m",
        "\e]0;title\a",
        "\ePdevice-control\e\\",
        "\e_application-command\e\\",
        "\e^privacy-message\e\\",
        "\u009B31mC1 red\u009B0m",
        "\u009Dtitle\u009C",
        "bell\a carriage\rreturn",
        "lone escape\e",
      ].join(" ")

      expect(described_class.strip_ansi(string)).to eq("red     C1 red  bell carriagereturn lone escape")
    end

    it "sanitises binary strings without changing their encoding" do
      string = "A\xFF\e[31mB".b
      sanitised = described_class.strip_ansi(string)

      expect([sanitised, sanitised.encoding]).to eq(["A\xFFB".b, Encoding::ASCII_8BIT])
    end
  end

  describe "::collapse_carriage_returns" do
    it "keeps only the final segment of a carriage-return-delimited progress bar" do
      expect(described_class.collapse_carriage_returns("#\r##\r### 100%")).to eq("### 100%")
    end

    it "collapses carriage returns independently on each real line" do
      expect(described_class.collapse_carriage_returns("a\rb\nc\rd")).to eq("b\nd")
    end

    it "returns the string unchanged when it has no carriage returns" do
      expect(described_class.collapse_carriage_returns("curl: (7) Couldn't connect to server")).to(
        eq("curl: (7) Couldn't connect to server"),
      )
    end

    it "keeps the last written content when the string ends with a trailing carriage return" do
      expect(described_class.collapse_carriage_returns("### 50%\r")).to eq("### 50%")
    end
  end

  describe "::begin_synchronized_update" do
    it "returns the DEC private mode 2026 set sequence" do
      expect(described_class.begin_synchronized_update).to eq("\033[?2026h")
    end
  end

  describe "::end_synchronized_update" do
    it "returns the DEC private mode 2026 reset sequence" do
      expect(described_class.end_synchronized_update).to eq("\033[?2026l")
    end
  end

  describe "::clear_to_end_of_screen" do
    it "returns the erase below sequence" do
      expect(described_class.clear_to_end_of_screen).to eq("\033[J")
    end
  end

  describe "::erase_line" do
    it "returns the erase in line sequence when $stdout is a TTY" do
      allow($stdout).to receive(:tty?).and_return(true)

      expect(described_class.erase_line).to eq("\033[K")
    end
  end

  describe "::size" do
    sig { returns(Queue) }
    let(:probe_started) { Queue.new }

    before do
      described_class.size_stale!
      allow(Utils).to receive(:popen_read_text).and_raise("unexpected subprocess")
    end

    after do
      described_class.size_stale!
    end

    sig {
      params(block: T.proc.returns(T.nilable([Integer, Integer])))
        .returns(T::Array[T.nilable([Integer, Integer])])
    }
    def sizes_before_and_after_resize(&block)
      PTY.open do |controller, terminal|
        controller.winsize = [40, 160]
        $stdin.reopen(terminal)
        original = yield
        controller.winsize = [50, 180]
        [original, yield]
      end
    end

    it "reads and memoises the terminal size without a subprocess" do
      sizes = sizes_before_and_after_resize { described_class.size }
      expect(sizes).to eq([[40, 160], [40, 160]])
    end

    it "reads the new terminal size after the cached size is reset" do
      sizes = sizes_before_and_after_resize do
        described_class.size_stale!
        [described_class.height, described_class.width]
      end
      expect(sizes).to eq([[40, 160], [50, 180]])
    end

    it "returns nil when stdin is redirected" do
      $stdin.reopen(File::NULL)

      expect(described_class.size).to be_nil
    end

    it "returns nil when stdin is closed" do
      original_stdin = $stdin
      $stdin = $stdin.dup
      $stdin.close

      expect(described_class.size).to be_nil
    ensure
      $stdin = original_stdin
    end

    it "retries a failed terminal size probe" do
      allow($stdin).to receive(:tty?).and_return(true)
      allow($stdin).to receive(:winsize).and_invoke(proc { raise Errno::ENOTTY }, proc { [40, 160] })

      expect([described_class.size, described_class.size]).to eq([nil, [40, 160]])
    end

    context "when reset while reading it" do
      before do
        allow($stdin).to receive(:tty?).and_return(true)
        # Reset during the probe, as a `SIGWINCH` handler can.
        allow($stdin).to receive(:winsize).and_invoke(
          proc {
            described_class.size_stale!
            [40, 160]
          },
          proc { [50, 180] },
        )
        described_class.size
      end

      it "re-reads the terminal size" do
        expect(described_class.size).to eq([50, 180])
      end
    end

    context "when a terminal size probe blocks" do
      sig { returns(Thread) }
      subject(:probing_thread) { Thread.new { described_class.size } }

      sig { returns(Queue) }
      let(:release_probe) { Queue.new }

      before do
        allow($stdin).to receive(:tty?).and_return(true)
        allow($stdin).to receive(:winsize).and_invoke(
          proc {
            probe_started << true
            release_probe.pop
            [40, 160]
          },
          proc { [40, 160] },
        )
      end

      after do
        release_probe << true
        probing_thread.value
      end

      it "does not expose an unfinished size to another thread" do
        probing_thread
        probe_started.pop(timeout: 5)
        expect(described_class.size).to eq([40, 160])
      end
    end
  end

  describe "::width" do
    specify do
      expect(described_class.width).to be_a(Integer).and(be >= 0)
    end
  end

  describe "::truncate" do
    it "truncates the text to the terminal width, minus 4, to account for '==> '" do
      allow(described_class).to receive(:width).and_return(15)

      expect([described_class.truncate("foobar something very long"), described_class.truncate("truncate")])
        .to eq(["foobar some", "truncate"])
    end

    it "doesn't truncate the text if the terminal is unsupported, i.e. the width is 0" do
      allow(described_class).to receive(:width).and_return(0)
      expect(described_class.truncate("foobar something very long")).to eq("foobar something very long")
    end
  end

  sig { returns(T::Array[String]) }
  def colour_codes
    [
      described_class.to_s,
      described_class.red.to_s,
      described_class.green.to_s,
      described_class.yellow.to_s,
      described_class.blue.to_s,
      described_class.magenta.to_s,
      described_class.cyan.to_s,
      described_class.default.to_s,
    ]
  end

  context "when $stdout is not a TTY" do
    before do
      allow($stdout).to receive(:tty?).and_return(false)
    end

    it "returns an empty string for all colors" do
      expect(colour_codes).to all(eq(""))
    end
  end

  context "when $stdout is a TTY" do
    before do
      allow($stdout).to receive(:tty?).and_return(true)
    end

    it "returns ANSI escape codes for colors" do
      expect(colour_codes).to eq(["", "\033[31m", "\033[32m", "\033[33m", "\033[34m", "\033[35m", "\033[36m",
                                  "\033[39m"])
    end

    it "returns an empty string for all colors when HOMEBREW_NO_COLOR is set" do
      ENV["HOMEBREW_NO_COLOR"] = "1"
      expect(colour_codes).to all(eq(""))
    end
  end
end
