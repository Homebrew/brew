# typed: strict
# frozen_string_literal: true

require "livecheck/progress"

RSpec.describe Homebrew::Livecheck::Progress do
  it "keeps non-interactive checks silent" do
    expect do
      progress = described_class.new(total: 1, enabled: false)
      progress.increment
      progress.finish
    end.not_to output.to_stderr
  end

  it "shows the count even when the terminal is too narrow for a bar" do
    allow(Tty).to receive(:width).and_return(6)
    expect do
      progress = described_class.new(total: 2, enabled: true)
      progress.increment
    end.to output(include("1/2")).to_stderr
  end

  it "leaves the last column free to avoid wrapping" do
    allow(Tty).to receive(:width).and_return(24)
    expect do
      progress = described_class.new(total: 2, enabled: true)
      progress.increment
    end.to output(end_with("\r Progress: [###...] 1/2#{Tty.clear_to_end}")).to_stderr
  end

  it "clears the previous bar when a wider count no longer leaves room for it" do
    allow(Tty).to receive(:width).and_return(21)
    expect do
      progress = described_class.new(total: 100, enabled: true)
      10.times { progress.increment }
    end.to output(end_with("\r Progress: [.] 9/100#{Tty.clear_to_end}\r10/100#{Tty.clear_to_end}")).to_stderr
  end

  it "labels interactive checks on stderr" do
    expect do
      progress = described_class.new(total: 1, enabled: true)
      progress.increment
      progress.finish
    end.to output(include("Running checks")).to_stderr
  end
end
