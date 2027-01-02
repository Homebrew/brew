# typed: strict
# frozen_string_literal: true

require "livecheck/livecheck"

RSpec.describe Homebrew::Livecheck do
  describe "::strategy_applicable?" do
    it "rejects a requested strategy that does not apply to the URL" do
      git = Homebrew::Livecheck::Strategy.from_symbol(:git)

      expect(described_class.strategy_applicable?(git, [], :git, url_spec: "https://brew.sh/")).to be(false)
    end
  end

  describe "::latest_version" do
    sig { returns(Formula) }
    def test_formula
      formula("test") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/test-0.0.1.tgz"

        livecheck do
          url "https://brew.sh/test/"
          regex(/test[._-]v?(\d+(?:\.\d+)+)\.t/i)
        end
      end
    end

    it "prints the messages of a strategy without matches and returns them as an error", :aggregate_failures do
      allow(Homebrew::Livecheck::Strategy).to receive(:page_content)
        .and_return({ messages: ["Unable to fetch the page"] })

      expect do
        expect(described_class.latest_version(test_formula))
          .to include(formula: "test", status: "error", messages: ["Unable to fetch the page"])
      end.to output("Unable to fetch the page\n").to_stdout
    end
  end
end
