# typed: strict
# frozen_string_literal: true

module Utils
  module Output
    module Mixin
      # Output a deprecation warning/error message.
      sig {
        params(method: String, replacement: T.nilable(T.any(String, Symbol)), disable: T::Boolean,
               disable_on: T.nilable(Time), disable_for_developers: T::Boolean, caller: T::Array[String]).void
      }
      def odeprecated(method, replacement = nil,
                      disable:                false,
                      disable_on:             nil,
                      disable_for_developers: true,
                      caller:                 send(:caller))
        replacement_message = if replacement
          "Use #{replacement} instead."
        else
          "There is no replacement."
        end

        disable = true if disable_on && disable_on <= Time.now
        verb = deprecation_verb(disable_on, disable:)

        # Try to show the most relevant location in message, i.e. (if applicable):
        # - Location in a formula.
        # - Location of caller of deprecated method (if all else fails).
        backtrace = caller

        return if ignore_deprecation?(backtrace)

        tap_message = deprecation_tap_message(backtrace)
        file, line, = backtrace.first.split(":")
        line = line.to_i if line.present?

        message = "Calling #{method} is #{verb}. #{replacement_message}#{tap_message}".freeze

        disable = true if disable_for_developers && Homebrew::EnvConfig.developer?
        if disable || Homebrew.raise_deprecation_exceptions?
          exception = MethodDeprecatedError.new(message)
          exception.set_backtrace(backtrace)
          begin
            raise exception
          rescue MethodDeprecatedError
            require "utils/github/actions"
            GitHub::Actions.puts_annotation_if_env_set!(:error, message, file:, line:)
            # Do not offer an already-rejected exception to Ignorable again.
            Kernel.raise
          end
        elsif !Homebrew.auditing?
          opoo_once message
        end
      end

      sig {
        params(method: String, replacement: T.nilable(T.any(String, Symbol)),
               disable_on: T.nilable(Time), disable_for_developers: T::Boolean, caller: T::Array[String]).void
      }
      def odisabled(method, replacement = nil,
                    disable_on:             nil,
                    disable_for_developers: true,
                    caller:                 send(:caller))
        # This odeprecated should stick around indefinitely.
        odeprecated(method, replacement, disable: true, disable_on:, disable_for_developers:, caller:)
      end

      private

      sig { params(disable_on: T.nilable(Time), disable: T::Boolean).returns(String) }
      def deprecation_verb(disable_on, disable:)
        return "disabled" if disable
        return "deprecated" unless disable_on

        "deprecated and will be disabled on #{disable_on.strftime("%Y-%m-%d")}"
      end

      sig { params(backtrace: T::Array[String]).returns(T.nilable(String)) }
      def deprecation_tap_message(backtrace)
        backtrace.each do |line|
          next unless (match = line.match(HOMEBREW_TAP_PATH_REGEX))

          require "tap"

          tap = Tap.fetch(match[:user].to_s, match[:repository].to_s)
          return "\n#{issue_reporting_message(tap)}\n  #{line.sub(/^(.*:\d+):.*$/, '\1')}\n\n"
        end
        nil
      end

      sig { params(backtrace: T::Array[String]).returns(T::Boolean) }
      def ignore_deprecation?(backtrace)
        # Don't throw deprecations at all for cached, .brew or .metadata files.
        backtrace.any? do |line|
          next true if line.include?(HOMEBREW_CACHE.to_s)
          next true if line.include?("/.brew/")
          next true if line.include?("/.metadata/")

          next false unless line.match?(HOMEBREW_TAP_PATH_REGEX)

          path = Pathname(line.split(":", 2).fetch(0))
          next false unless path.file?
          next false unless path.readable?

          formula_contents = path.read
          formula_contents.include?(" deprecate! ") || formula_contents.include?(" disable! ")
        end
      end
    end
  end
end
