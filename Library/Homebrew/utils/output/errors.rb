# typed: strict
# frozen_string_literal: true

autoload :Formula, "formula"
autoload :Tap, "tap"

module Utils
  module Output
    module Mixin
      # Print an error message.
      #
      # @api public
      # Keep in sync with `onoe` in Library/Homebrew/utils.sh.
      sig { params(message: T.any(String, Exception)).void }
      def onoe(message)
        require "utils/github/actions"
        return if GitHub::Actions.puts_annotation_if_env_set!(:error, message.to_s)

        require "utils/formatter"

        Tty.with($stderr) do |stderr|
          stderr.puts Formatter.error(message, label: "Error")
        end
      end

      # Print an error message and fail at the end of the program.
      #
      # @api public
      sig { params(error: T.any(String, Exception)).void }
      def ofail(error)
        onoe error
        Homebrew.failed = true
      end

      # Without a destination, return guidance only if this configuration redirects issue reports.
      sig {
        params(destination: T.nilable(T.any(String, Symbol, Tap)), tier: T.nilable(T.any(Integer, Symbol)),
               formula: T.nilable(Formula), build_options: T::Array[String], tap_action: String)
          .returns(T.nilable(String))
      }
      def issue_reporting_message(
        destination = nil, tier: nil, formula: nil, build_options: [], tap_action: "Report this issue"
      )
        unless tier
          require "diagnostic"
          tier = Homebrew::Diagnostic.support_tier(formula:, build_options:)
        end
        provider = OS.third_party_homebrew
        issues_url = OS::ISSUES_URL
        if tier == :unsupported || provider&.tier == :unsupported || (tier == 1 && issues_url.nil?)
          return Formatter.bold("Do not file issues for this configuration.")
        end

        if provider
          message = "Report problems specific to this configuration to the third-party provider."
          url = provider.issues_url
          return url ? "#{message}\n  #{Formatter.url(url)}" : message
        end

        if destination.is_a?(Tap) && (tier == 1 || !destination.official?)
          message = "#{tap_action} to the #{destination.full_name} tap"
          url = destination.issues_url
          return url ? "#{message}:\n  #{Formatter.url(url)}" : "#{message}."
        end

        if [2, 3].include?(tier)
          return <<~EOS.chomp
            Please do not file Homebrew issues for problems specific to Tier #{tier}.
            Ask the community on Homebrew Discussions:
              #{Formatter.url("https://github.com/orgs/Homebrew/discussions")}
          EOS
        end

        reporting_instructions(destination, issues_url)
      end

      # Print an error message and fail immediately.
      #
      # @api public
      # Keep in sync with `odie` in Library/Homebrew/utils.sh.
      sig { params(error: T.any(String, Exception)).returns(T.noreturn) }
      def odie(error)
        onoe error
        exit 1
      end

      private

      sig {
        params(destination: T.nilable(T.any(String, Symbol, Tap)), issues_url: T.nilable(String))
          .returns(T.nilable(String))
      }
      def reporting_instructions(destination, issues_url)
        case destination
        when :homebrew then "Before reporting this issue, read:\n  #{Formatter.url(issues_url)}" if issues_url
        when String then "If reporting this issue, use:\n  #{Formatter.url(destination)}"
        end
      end
    end
  end
end
