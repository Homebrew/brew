# typed: true
# frozen_string_literal: true

require "formula"

RSpec.describe Formula do
  def formula(*args, **kwargs, &block)
    super do
      T.bind(self, T.class_of(Formula))
      url "file://#{TEST_FIXTURE_DIR}/tarballs/testball-0.1.tbz"
      instance_eval(&block) if block
    end
  end

  describe "#brew" do
    context "when the checksum matches" do
      let(:test_formula) do
        formula do
          T.bind(self, T.class_of(Formula))
          sha256 TESTBALL_SHA256
        end
      end

      it "does not raise an error" do
        expect do
          test_formula.brew do
            # do nothing
          end
        end.not_to raise_error
      end
    end

    context "when the checksum doesn't match" do
      let(:test_formula) do
        formula do
          T.bind(self, T.class_of(Formula))
          sha256 "dcbf5f44743b74add648c7e35e414076632fa3b24463d68d1f6afc5be77024f8"
        end
      end

      it "raises an error" do
        expect do
          test_formula.brew do
            # do nothing
          end
        end.to raise_error(ChecksumMismatchError)
      end
    end
  end
end
