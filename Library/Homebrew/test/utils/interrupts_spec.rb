# typed: true
# frozen_string_literal: true

require "utils/interrupts"

RSpec.describe Utils::Interrupts do
  describe "::ignore" do
    # Runs the handler `ignore` installed, as a Ctrl-C arriving now would, without sending
    # a signal that RSpec's own handler could see.
    def interrupt_inside_ignore
      handler = Signal.trap(:INT, "IGNORE")
      Signal.trap(:INT, handler)
      raise "`ignore` did not trap SIGINT" unless handler.is_a?(Proc)

      handler.call
    end

    it "returns the block's value when nothing interrupts it" do
      expect(described_class.ignore { :done }).to be(:done)
    end

    context "with an interrupt on the main thread" do
      subject(:ignore_interrupt) do
        described_class.ignore do
          interrupt_inside_ignore
          events << :finished
        end
      end

      let(:events) { [] }

      it "defers it until the block finishes", :aggregate_failures do
        expect { ignore_interrupt }.to raise_error(Interrupt).and output(/One sec, cleaning up/).to_stderr
        expect(events).to eq([:finished])
      end
    end

    context "with an interrupt ignored by another thread" do
      subject(:wait_for_worker) do
        # Only start once both expectations are in place.
        start_worker << true
        worker.join
        sleep 1
      end

      let(:start_worker) { Queue.new }

      let!(:worker) do
        Thread.new do
          Thread.current.report_on_exception = false
          start_worker.pop
          described_class.ignore { interrupt_inside_ignore }
          :finished
        rescue Interrupt => e
          e
        end
      end

      it "raises the deferred Interrupt on the main thread", :aggregate_failures,
         timeout: 5 do
        expect { wait_for_worker }.to raise_error(Interrupt).and output(/One sec, cleaning up/).to_stderr
        expect(worker.value).to be(:finished)
      end
    end
  end
end
