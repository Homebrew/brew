# typed: strict
# frozen_string_literal: true

require "cask/denylist"

RSpec.describe Cask::Denylist, :cask do
  describe "::reason" do
    matcher :disallow do |name|
      match do |expected|
        expected.reason(name)
      end
    end

    test_each(%w[
      adobe-after-effects adobe-illustrator adobe-indesign adobe-photoshop adobe-premiere pharo
    ]) do |token|
      it "disallows #{token}" do
        expect(described_class).to disallow(token)
      end
    end

    test_each(%w[adobe-air allowed-cask]) do |token|
      it "allows #{token}" do
        expect(described_class).not_to disallow(token)
      end
    end
  end
end
