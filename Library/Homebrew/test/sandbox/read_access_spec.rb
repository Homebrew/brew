# typed: strict
# frozen_string_literal: true

require "sandbox"

RSpec.describe Sandbox do
  describe "#deny_read_home" do
    it "skips a credential path that disappears while it is checked" do
      home = mktmpdir.realpath
      [home/".aws", home/".docker"].each(&:mkpath)
      allow(Dir).to receive(:home).with(ENV.fetch("USER")).and_return(home.to_s)
      allow(File).to receive(:realpath).and_call_original
      allow(File).to receive(:realpath).with((home/".aws").to_s, any_args).and_raise(Errno::ENOENT)
      sandbox = described_class.new

      sandbox.deny_read_home(except: :git)

      expect(sandbox.denied_read_paths).to eq([(home/".docker").to_s])
    end
  end
end
