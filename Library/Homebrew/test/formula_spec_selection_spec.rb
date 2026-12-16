# typed: strict
# frozen_string_literal: true

require "formula"

RSpec.describe Formula do
  describe "::new" do
    describe "default spec selection" do
      sig { returns(Formula) }
      let(:f) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          head "foo"
        end
      end

      it "selects stable by default" do
        expect(f).to be_stable
      end
    end

    it "selects stable when exclusive" do
      f = formula(url: "foo-1.0")
      expect(f).to be_stable
    end

    it "selects HEAD when exclusive" do
      f = formula do
        T.bind(self, T.class_of(Formula))
        head "foo"
      end
      expect(f).to be_head
    end

    context "with an incomplete spec" do
      sig { returns(Formula) }
      let(:f) do
        formula do
          T.bind(self, T.class_of(Formula))
          sha256 TEST_SHA256
          version "1.0"
          head "foo"
        end
      end

      it "does not select the spec" do
        expect(f).to be_head
      end
    end

    context "with an incomplete stable spec" do
      sig { returns(Formula) }
      let(:f) do
        formula do
          T.bind(self, T.class_of(Formula))
          sha256 TEST_SHA256
          head "foo"
        end
      end

      it "does not set the stable spec" do
        expect([f.stable, f]).to match([be_nil, be_head])
      end
    end

    context "when requested" do
      sig { returns(Formula) }
      let(:f) do
        formula("test", spec: :head) do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          head "foo"
        end
      end

      it "selects HEAD" do
        expect(f).to be_head
      end
    end

    it "does not raise an error for a missing spec" do
      f = formula("test", spec: :head, url: "foo-1.0")

      expect(f).to be_stable
    end

    context "with a requested method that is not a spec" do
      sig { returns(Formula) }
      let(:f) do
        formula("test", spec: :run_post_install_steps) do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"

          define_method(:run_post_install_steps) { raise "called" }
        end
      end

      it "does not call the method" do
        expect(f).to be_stable
      end
    end
  end
end
