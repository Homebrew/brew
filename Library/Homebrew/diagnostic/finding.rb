# typed: strict
# frozen_string_literal: true

require "utils/output"

module Homebrew
  # Module containing diagnostic checks.
  module Diagnostic
    extend Utils::Output::Mixin

    class Finding
      class Remediation
        sig { returns(String) }
        attr_accessor :text

        sig { returns(T::Array[String]) }
        attr_reader :commands

        sig { params(commands: T::Array[String], text: String).void }
        def initialize(commands: [], text: "")
          @commands = commands
          @text = text
        end

        sig { returns(String) }
        def to_s
          return "" if @commands.empty? && @text.empty?

          @text.presence || "You can solve this by running:\n  #{@commands.join("\n  ")}"
        end

        sig { returns({ commands: T::Array[String], text: String }) }
        def to_h
          { commands:, text: }
        end
      end

      sig { returns(String) }
      attr_reader :text

      sig { returns(T.any(Integer, Symbol)) }
      attr_reader :tier

      sig { returns(T::Array[String]) }
      attr_reader :affects

      sig { returns(T::Array[String]) }
      attr_reader :links

      sig { returns(T.nilable(Remediation)) }
      attr_reader :remediation

      sig { params(text: String, tier: T.any(Integer, Symbol), affects: T::Array[String], links: T::Array[String], remediation: T.nilable(T.any(Remediation, String))).void }
      def initialize(text, tier: 1, affects: [], links: [], remediation: nil)
        @text = text
        @tier = tier
        @affects = affects
        @links = links

        remediation = Remediation.new(text: remediation) if remediation.is_a?(String)
        @remediation = T.let(remediation, T.nilable(Remediation))
      end

      sig {
        returns({
          text:        String,
          tier:        T.any(Integer, Symbol),
          affects:     T::Array[String],
          links:       T::Array[String],
          remediation: T.nilable({ commands: T::Array[String], text: String }),
        })
      }
      def to_h
        {
          text:,
          tier:,
          affects:,
          links:,
          remediation: @remediation&.to_h,
        }
      end

      sig { returns(String) }
      def to_s
        <<~EOS.rstrip
          #{text}
          #{remediation.to_s.strip}
        EOS
      end

      sig { params(tiers: T::Array[T.any(Integer, Symbol)]).returns(T.any(Integer, Symbol)) }
      def self.support_tier(tiers)
        return :unsupported if tiers.include?(:unsupported)

        tiers.grep(Integer).max || 1
      end

      sig { params(tier: T.any(Integer, String, Symbol)).returns(T.nilable(String)) }
      def self.support_tier_message(tier:)
        return if tier.to_s == "1"

        tier = :unsupported if tier == "unsupported"
        tier = tier.to_i if tier.is_a?(String)
        tier_title, tier_slug = if tier == :unsupported
          ["an Unsupported", "unsupported"]
        else
          ["a Tier #{tier}", "tier-#{tier}"]
        end

        <<~EOS
          This is #{tier_title} configuration:
            #{Formatter.url("https://docs.brew.sh/Support-Tiers##{tier_slug}")}
          #{Utils::Output.issue_reporting_message(:homebrew, tier:)}
        EOS
      end
    end
  end
end
