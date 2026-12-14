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
      worker_error = T.let(nil, T.nilable(Exception))
      worker_finished = T.let(false, T::Boolean)
      start_worker = Queue.new
      worker = Thread.new do
        Thread.current.report_on_exception = false
        start_worker.pop
        described_class.ignore { interrupt_inside_ignore }
        worker_finished = true
      rescue Interrupt => e
        worker_error = e
      end

      expect do
        expect do
          # Only start once both expectations are in place.
          start_worker << true
          worker.join
          sleep 1
        end.to raise_error(Interrupt)
      end.to output(/One sec, cleaning up/).to_stderr
      worker.join
      expect(worker_error).to be_nil
      expect(worker_finished).to be(true)
    end
  end
end
