# typed: true
# frozen_string_literal: true

require "formula"

RSpec.describe Formula do
  describe "::new" do
    matcher :fail_with_invalid do |attr|
      T.bind(self, T.class_of(RSpec::Matchers::DSL::Matcher))

      match do |actual|
        T.bind(self, RSpec::Matchers::DSL::Matcher)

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

    it "can't override the `brew` method" do
      expect do
        formula do
          T.bind(self, T.class_of(Formula))
          def brew; end
        end
      end.to raise_error(
        RuntimeError,
        Regexp.union(
          /\AFormula subclasses cannot override `brew`\.\z/,
          /\AThe method `brew` on #{described_class} was declared as final/o,
        ),
      )
    end

    it "validates the `name`" do
      expect do
        formula "name with spaces" do
          T.bind(self, T.class_of(Formula))
          url "foo"
          version "1.0"
        end
      end.to fail_with_invalid :name
    end

    it "validates the `url`" do
      expect do
        formula do
          T.bind(self, T.class_of(Formula))
          url ""
          version "1"
        end
      end.to fail_with_invalid :url
    end

    it "validates the `version`" do
      expect do
        formula do
          T.bind(self, T.class_of(Formula))
          url "foo"
          version "version with spaces"
        end
      end.to fail_with_invalid :version

      expect do
        formula do
          T.bind(self, T.class_of(Formula))
          url "foo"
          version ""
        end
      end.to fail_with_invalid :version

      expect do
        formula do
          T.bind(self, T.class_of(Formula))
          url "foo"
          version nil
        end
      end.to fail_with_invalid :version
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
