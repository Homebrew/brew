# typed: true
# frozen_string_literal: true

require "formula"

RSpec.describe Formula do
  describe "::new" do
    matcher :fail_with_invalid do |attr|
      match do |actual|
        expect do
          actual.call
        rescue FormulaValidationError => e
          expect(e.attr).to eq(attr)
          raise e
        end.to raise_error(FormulaValidationError)
      end

      def supports_block_expectations?
        true
      end
    end

    context "with a `brew` override" do
      let(:test_formula) do
        formula do
          T.bind(self, T.class_of(Formula))
          def brew; end
        end
      end

      let(:override_error) do
        Regexp.union(
          /\AFormula subclasses cannot override `brew`\.\z/,
          /\AThe method `brew` on #{described_class} was declared as final/o,
        )
      end

      it "rejects the override" do
        expect { test_formula }.to raise_error(RuntimeError, override_error)
      end
    end

    context "with an invalid name" do
      let(:test_formula) do
        formula "name with spaces" do
          T.bind(self, T.class_of(Formula))
          url "foo"
          version "1.0"
        end
      end

      it "validates the `name`" do
        expect { test_formula }.to fail_with_invalid :name
      end
    end

    context "with an invalid URL" do
      let(:test_formula) do
        formula do
          T.bind(self, T.class_of(Formula))
          url ""
          version "1"
        end
      end

      it "validates the `url`" do
        expect { test_formula }.to fail_with_invalid :url
      end
    end

    test_each(["version with spaces", "", nil]) do |invalid_version|
      context "with version #{invalid_version.inspect}" do
        let(:test_formula) do
          formula do
            T.bind(self, T.class_of(Formula))
            url "foo"
            version invalid_version
          end
        end

        it "rejects the version" do
          expect { test_formula }.to fail_with_invalid :version
        end
      end
    end

    specify "HEAD-only is valid" do
      f = formula do
        T.bind(self, T.class_of(Formula))
        head "foo"
      end

      expect(f).to be_head
    end

    it "fails when Formula is empty" do
      expect do
        formula do
          T.bind(self, T.class_of(Formula))
          # do nothing
        end
      end.to raise_error(FormulaSpecificationError)
    end
  end
end
