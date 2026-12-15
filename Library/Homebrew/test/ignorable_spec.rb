# typed: true
# frozen_string_literal: true

require "ignorable"

RSpec.describe Ignorable do
  def raise_runtime_error
    raise "raised in block"
  end

  describe "::hook_raise" do
    context "when the handler returns :ignore" do
      let(:result) do
        steps = []
        described_class.hook_raise(on_ignorable: ->(_e) { :ignore }) do
          steps << :before
          raise_runtime_error
          steps << :after
          steps
        end
      end

      it "resumes execution after the raise site" do
        expect(result).to eq([:before, :after])
      end
    end

    it "extends exceptions passed to the handler with ExceptionMixin" do
      exception = T.let(nil, T.nilable(Exception))
      described_class.hook_raise(on_ignorable: lambda { |e|
        exception = e
        :ignore
      }) { raise_runtime_error }
      expect(exception).to be_a(Ignorable::ExceptionMixin)
    end

    context "when the handler returns :raise and the block rescues the error" do
      let(:result) do
        described_class.hook_raise(on_ignorable: ->(_e) { :raise }) do
          raise_runtime_error
        rescue RuntimeError
          :rescued_in_block
        end
      end

      it "raises at the raise site" do
        expect(result).to eq(:rescued_in_block)
      end
    end

    it "propagates unrescued exceptions when the handler returns :raise" do
      expect do
        described_class.hook_raise(on_ignorable: ->(_e) { :raise }) { raise_runtime_error }
      end.to raise_error(RuntimeError, "raised in block")
    end

    context "when the handler returns :raise and records the backtrace" do
      let(:raised_exception) do
        yielded_backtrace = T.let(nil, T.nilable(T::Array[String]))
        exception = nil
        begin
          described_class.hook_raise(on_ignorable: lambda { |e|
            yielded_backtrace = e.backtrace.dup
            :raise
          }) { raise_runtime_error }
        rescue RuntimeError => e
          exception = e
        end
        [exception, yielded_backtrace]
      end

      it "preserves the exception backtrace" do
        exception, yielded_backtrace = raised_exception
        expect(exception).to have_attributes(backtrace: yielded_backtrace)
      end
    end

    context "with a handler that raises" do
      subject(:run_hook) do
        described_class.hook_raise(on_ignorable: ->(e) { raise e }) do
          raise_runtime_error
        ensure
          steps << :ensure
        end
      end

      let!(:steps) { [] }

      it "runs the block's ensure blocks when the handler raises", :aggregate_failures do
        expect { run_hook }.to raise_error(RuntimeError, "raised in block")
        expect(steps).to eq([:ensure])
      end
    end

    it "does not consult the handler for exceptions not raised from Ruby code" do
      expect do
        described_class.hook_raise(on_ignorable: ->(_e) { :ignore }) { Integer("nope") }
      end.to raise_error(ArgumentError)
    end

    it "does not consult the handler for ScriptError" do
      expect do
        described_class.hook_raise(on_ignorable: ->(_e) { :ignore }) { raise NotImplementedError }
      end.to raise_error(NotImplementedError)
    end

    it "restores the original raise afterwards" do
      described_class.hook_raise(on_ignorable: ->(_e) { :raise }) { :noop }
      expect(Object.instance_method(:raise).owner).to eq(Kernel)
    end

    context "when an exception propagates" do
      before do
        described_class.hook_raise(on_ignorable: ->(_e) { :raise }) { raise_runtime_error }
      rescue RuntimeError
        nil
      end

      it "restores the original raise" do
        expect(Object.instance_method(:fail).owner).to eq(Kernel)
      end
    end
  end
end
