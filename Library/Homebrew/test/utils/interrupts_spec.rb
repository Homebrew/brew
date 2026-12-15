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

    it "raises the deferred Interrupt once the block has finished", :aggregate_failures do
      finished = T.let(false, T::Boolean)

      expect do
        expect do
          described_class.ignore do
            interrupt_inside_ignore
            finished = true
          end
        end.to raise_error(Interrupt)
      end.to output(/One sec, cleaning up/).to_stderr
      expect(finished).to be(true)
    end

    it "raises the deferred Interrupt on the main thread when another thread ignored it", :aggregate_failures,
       timeout: 5 do
      start_worker = Queue.new
      worker = Thread.new do
        Thread.current.report_on_exception = false
        start_worker.pop
        described_class.ignore { interrupt_inside_ignore }
        :finished
      rescue Interrupt => e
        e
      end

      expect do
        # Only start once both expectations are in place.
        start_worker << true
        worker.join
        sleep 1
      end.to raise_error(Interrupt).and output(/One sec, cleaning up/).to_stderr
      expect(worker.value).to be(:finished)
    end
  end
end
