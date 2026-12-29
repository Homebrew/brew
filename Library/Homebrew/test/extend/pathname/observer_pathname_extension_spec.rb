# typed: strict
# frozen_string_literal: true

require "extend/pathname"

RSpec.describe ObserverPathnameExtension do
  include Context

  sig { returns(Pathname) }
  let(:directory) { (mktmpdir/"observed").extend(described_class) }

  before do
    ENV["CI"] = "1"
    described_class.reset_counts!
  end

  after { described_class.reset_counts! }

  context "when verbose on CI" do
    it "prints each operation" do
      with_context(verbose: true) do
        expect { directory.mkpath }.to output("mkdir -p #{directory}\n").to_stdout
      end
    end

    it "only prints a single notice once the maximum number of operations is reached" do
      described_class.n = 100

      with_context(verbose: true) do
        expect { 2.times { directory.mkpath } }
          .to output("Only the first 100 operations were output.\n").to_stdout
      end
    end
  end

  context "when not verbose on CI" do
    it "prints nothing" do
      expect { directory.mkpath }.not_to output.to_stdout
    end
  end
end
