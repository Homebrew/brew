# typed: strict
# frozen_string_literal: true

module Homebrew
  module TestBot
    class Step
      sig { returns(String) }
      def command_trimmed
        command.reject { |arg| arg.to_s.start_with?("--exclude") }
               .join(" ")
               .delete_prefix("#{HOMEBREW_LIBRARY}/Taps/")
               .delete_prefix("#{HOMEBREW_PREFIX}/")
               .delete_prefix("/usr/bin/")
      end

      sig { returns(String) }
      def command_short
        (@command - %W[
          brew
          -C
          #{HOMEBREW_PREFIX}
          #{HOMEBREW_REPOSITORY}
          #{@repository}
          #{Dir.pwd}
          --force
          --retry
          --verbose
          --json
        ].freeze).join(" ")
          .gsub(HOMEBREW_PREFIX.to_s, "")
          .gsub(HOMEBREW_REPOSITORY.to_s, "")
          .gsub(@repository.to_s, "")
          .gsub(Dir.pwd, "")
      end

      sig { returns(T::Boolean) }
      def passed?
        @status == :passed
      end

      sig { returns(T::Boolean) }
      def failed?
        @status == :failed
      end

      sig { returns(T::Boolean) }
      def ignored?
        @status == :ignored
      end

      sig { void }
      def puts_command
        puts Formatter.headline(command_trimmed, color: :blue)
      end

      sig { void }
      def puts_result
        puts Formatter.headline(Formatter.error("FAILED"), color: :red) unless passed?
      end

      sig { returns(T::Boolean) }
      def output?
        @output.present?
      end

      # The execution time of the task.
      # Precondition: Step#run has been called.
      # @return execution time in seconds
      sig { returns(Float) }
      def time
        started_at = start_time
        finished_at = end_time
        raise "#{command_short} has not finished running" if started_at.nil? || finished_at.nil?

        finished_at - started_at
      end

      sig { void }
      def puts_full_output
        return if @output.blank? || @verbose

        puts_in_github_actions_group("Full #{command_short} output") do
          puts @output
        end
      end
    end
  end
end
