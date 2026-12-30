# typed: strict
# frozen_string_literal: true

require "download_queue"

RSpec.describe Homebrew::DownloadQueue::Spinner do
  describe "#to_s" do
    it "moves on to the next frame once a tenth of a second has passed" do
      started = Time.now
      allow(Time).to receive(:now).and_return(started, started + 0.05, started + 0.2)
      spinner = described_class.new

      expect([spinner.to_s, spinner.to_s]).to eq(["⠋", "⠙"])
    end
  end
end
