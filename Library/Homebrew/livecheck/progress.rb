# typed: strict
# frozen_string_literal: true

module Homebrew
  module Livecheck
    # Displays and clears progress without writing to the JSON output stream.
    class Progress
      sig { params(total: Integer, enabled: T::Boolean).void }
      def initialize(total:, enabled:)
        @total = total
        @enabled = enabled
        @current = T.let(0, Integer)
        return unless enabled

        Tty.with($stderr) do |stderr|
          stderr.puts Formatter.headline("Running checks", color: :blue)
        end

        render
      end

      sig { void }
      def increment
        return unless @enabled

        @current += 1
        render
      end

      sig { void }
      def finish
        return unless @enabled

        $stderr.puts
        Tty.with($stderr) do |stderr|
          erase = "#{Tty.up}#{Tty.erase_line}" * 2
          stderr.print "#{Tty.begin_synchronized_update}#{erase}#{Tty.end_synchronized_update}" unless erase.empty?
        end
      end

      private

      sig { void }
      def render
        count = "#{@current}/#{@total}"
        prefix = " Progress: ["
        suffix = "] #{count}"
        width = Tty.width - prefix.length - suffix.length - 1
        if width.positive? && @total.positive?
          filled = width * @current / @total
          bar = ("#" * filled).ljust(width, ".")
          count = "#{prefix}#{bar}#{suffix}"
        end
        $stderr.print "\r#{count}#{Tty.clear_to_end}"
      end
    end
  end
end
