# typed: strict
# frozen_string_literal: true

require "rubocops/shared/helper_functions"

module RuboCop
  module Cop
    # This module performs common checks the `desc` field in both formulae and casks.
    # @requires_ancestor: RuboCop::Cop::Base
    module DescHelper
      include HelperFunctions

      MAX_DESC_LENGTH = 80

      VALID_LOWERCASE_WORDS = %w[
        iOS
        iPhone
        macOS
      ].freeze

      sig { params(type: Symbol, name: T.nilable(String), desc_call: T.nilable(RuboCop::AST::Node)).void }
      def audit_desc(type, name, desc_call)
        # Check if a desc is present.
        if desc_call.nil?
          problem "#{type.to_s.capitalize} should have a `desc` (description)."
          return
        end

        @offensive_node = T.let(desc_call, T.nilable(RuboCop::AST::Node))
        @name = T.let(name, T.nilable(String))

        desc = T.cast(desc_call, RuboCop::AST::SendNode).first_argument

        # Check if the desc is empty.
        if desc.nil? || (desc_length = string_content(desc).length).zero?
          problem "The `desc` (description) should not be an empty string."
          return
        end

        # Check the desc for leading whitespace.
        desc_problem "Description shouldn't have leading spaces." if regex_match_group(desc, /^\s+/)

        # Check the desc for trailing whitespace.
        desc_problem "Description shouldn't have trailing spaces." if regex_match_group(desc, /\s+$/)

        # Check if "command-line" is spelled incorrectly in the desc.
        if (match = regex_match_group(desc, /command ?line/i))
          c = match.to_s[0]
          desc_problem "Description should use \"#{c}ommand-line\" instead of \"#{match}\"."
        end

        # Check if the desc starts with an article.
        desc_problem "Description shouldn't start with an article." if regex_match_group(desc, /^(?:the|an?)(?=\s)/i)

        # Check if invalid lowercase words are at the start of a desc.
        if !VALID_LOWERCASE_WORDS.include?(string_content(desc).split.first) && regex_match_group(desc, /^[a-z]/)
          desc_problem "Description should start with a capital letter."
        end

        # Check if the desc starts with the formula's or cask's name.
        name_pattern = name.delete("-").chars.join('[\s\-]?') if name
        if name_pattern && regex_match_group(desc, /^#{name_pattern}\b/i)
          desc_problem "Description shouldn't start with the #{type} name."
        end

        audit_desc_platform_and_length(type, desc, desc_length)
      end

      # Auto correct desc problems. `regex_match_group` must be called before this to populate @offense_source_range.
      sig { params(message: String).void }
      def desc_problem(message)
        add_offense(offensive_source_range, message:) do |corrector|
          offensive_node = @offensive_node
          next if offensive_node.nil?

          match_data = offensive_node.source&.match(/\A(?<quote>["'])(?<correction>.*)(?:\k<quote>)\Z/)
          next if match_data.nil?

          correction = match_data[:correction]
          quote = match_data[:quote]

          next if correction.nil?

          correction.gsub!(/^\s+/, "")
          correction.gsub!(/\s+$/, "")

          correction.sub!(/^(?:the|an?)\s+/i, "")

          first_word = correction.split.first
          unless VALID_LOWERCASE_WORDS.include?(first_word)
            first_char = first_word.to_s[0]
            correction[0] = first_char.upcase if first_char
          end

          correction.gsub!(/ommand ?line/i, "ommand-line")
          correction.gsub!(/(^|[^a-z])#{@name}([^a-z]|$)/i, "\\1\\2")
          correction.gsub!(/\s?\p{So}/, "")
          correction.gsub!(/^\s+/, "")
          correction.gsub!(/\s+$/, "")
          correction.gsub!(/\.$/, "")

          next if correction == match_data[:correction]

          corrector.replace(offensive_node, "#{quote}#{correction}#{quote}")
        end
      end

      private

      sig { params(type: Symbol, desc: RuboCop::AST::Node, desc_length: Integer).void }
      def audit_desc_platform_and_length(type, desc, desc_length)
        if type == :cask &&
           (match = regex_match_group(desc, /\b(macOS|Mac(?: ?OS(?: ?X)?)?|OS ?X)(?! virtual machines?)\b/i)) &&
           match[1] != "MAC"
          add_offense(offensive_source_range, message: "Description shouldn't contain the platform.")
        end

        # Check if a full stop is used at the end of a desc (apart from in the case of "etc.").
        if regex_match_group(desc, /(?<!etc)\.$/)
          desc_problem "Description shouldn't end with a full stop."
        end

        # Check if the desc contains Unicode emojis or symbols (Unicode Other Symbols category).
        desc_problem "Description shouldn't contain Unicode emojis or symbols." if regex_match_group(desc, /\p{So}/)

        # Check if the desc length exceeds maximum length.
        return if desc_length <= MAX_DESC_LENGTH

        problem "Description is too long. It should be less than #{MAX_DESC_LENGTH} characters. " \
                "The current length is #{desc_length}."
      end
    end
  end
end
