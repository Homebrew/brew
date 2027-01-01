# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    module Homebrew
      # Checks code that can be written more easily using
      # `Object#presence` defined by Active Support.
      #
      # Based on [`Rails/Presence`](https://github.com/rubocop/rubocop-rails/blob/master/lib/rubocop/cop/rails/presence.rb).
      # Keep the two in sync.
      #
      # ### Examples
      #
      # ```ruby
      # # bad
      # a.present? ? a : nil
      #
      # # bad
      # !a.present? ? nil : a
      #
      # # bad
      # a.blank? ? nil : a
      #
      # # bad
      # !a.blank? ? a : nil
      #
      # # good
      # a.presence
      # ```
      #
      # ```ruby
      # # bad
      # a.present? ? a : b
      #
      # # bad
      # !a.present? ? b : a
      #
      # # bad
      # a.blank? ? b : a
      #
      # # bad
      # !a.blank? ? a : b
      #
      # # good
      # a.presence || b
      # ```
      #
      # ```ruby
      # # bad
      # a.present? ? a.foo : nil
      #
      # # bad
      # !a.present? ? nil : a.foo
      #
      # # bad
      # a.blank? ? nil : a.foo
      #
      # # bad
      # !a.blank? ? a.foo : nil
      #
      # # good
      # a.presence&.foo
      # ```
      #
      # ```ruby
      # # good
      # a.present? ? a[1] : nil
      #
      # # good
      # a[:key] = value if a.present?
      #
      # # good
      # a.present? ? a > 1 : nil
      # ```
      class Presence < Base
        include RangeHelp
        extend AutoCorrector

        MSG = "Use `%<prefer>s` instead of `%<current>s`."

        def_node_matcher :redundant_receiver_and_other, <<~PATTERN
          {
            (if
              {(send $_recv :blank?) (send (send $_recv :present?) :!)}
              $!begin
              _recv
            )
            (if
              {(send $_recv :present?) (send (send $_recv :blank?) :!)}
              _recv
              $!begin
            )
          }
        PATTERN

        def_node_matcher :redundant_receiver_and_chain, <<~PATTERN
          {
            (if
              {(send $_recv :blank?) (send (send $_recv :present?) :!)}
              {nil? nil_type?}
              $(send _recv ...)
            )
            (if
              {(send $_recv :present?) (send (send $_recv :blank?) :!)}
              $(send _recv ...)
              {nil? nil_type?}
            )
          }
        PATTERN

        sig { params(node: RuboCop::AST::IfNode).void }
        def on_if(node)
          return if node.elsif?

          redundant_receiver_and_other(node) do |receiver, other|
            return if ignore_other_node?(other) || receiver.nil?

            register_offense(node, replacement(node, receiver, other))
          end

          redundant_receiver_and_chain(node) do |receiver, chain|
            return if receiver.nil? || chain.assignment? || chain.operator_method?

            replacement = "#{receiver.source}.presence&.#{chain.method_name}"
            arguments = chain.arguments.map(&:source).join(", ")
            replacement += "(#{arguments})" if chain.arguments?
            register_offense(node, replacement)
          end
        end

        private

        sig { params(node: RuboCop::AST::IfNode, replacement: String).void }
        def register_offense(node, replacement)
          # The replacement only has the opening `<<~EOS` of a heredoc, not its text.
          return if node.each_descendant.grep(RuboCop::AST::StrNode).any? do |string|
            string.heredoc? && node.source_range&.contains?(string.loc.heredoc_end)
          end

          add_offense(node, message: message(node, replacement)) do |corrector|
            corrector.replace(node, replacement)
          end
        end

        sig { params(node: T.nilable(RuboCop::AST::Node)).returns(T::Boolean) }
        def ignore_other_node?(node)
          return false unless node

          node.type?(:if, :rescue, :while)
        end

        sig { params(node: RuboCop::AST::IfNode, replacement: String).returns(String) }
        def message(node, replacement)
          prefer = replacement.gsub(/^\s*|\n/, "")
          current = current(node).gsub(/^\s*|\n/, "")
          format(MSG, prefer:, current:)
        end

        sig { params(node: RuboCop::AST::IfNode).returns(String) }
        def current(node)
          if !node.ternary? && node.source&.include?("\n")
            condition = node.loc.keyword.with(end_pos: node.condition.loc.selector.end_pos).source
            "#{condition} ... end"
          else
            node.source.to_s.gsub(/\n\s*/, " ")
          end
        end

        sig {
          params(node: RuboCop::AST::IfNode, receiver: RuboCop::AST::Node, other: T.nilable(RuboCop::AST::Node))
            .returns(String)
        }
        def replacement(node, receiver, other)
          or_source = if other && !other.nil_type?
            source = other.source
            if other.is_a?(RuboCop::AST::SendNode) && unparenthesised_call?(other)
              method = range_between(other.source_range&.begin_pos, other.loc.selector.end_pos).source
              arguments = other.arguments.map(&:source).join(", ")
              source = "#{method}(#{arguments})"
            end

            # Add parentheses if `||` binds tighter than the source, e.g. `b and c`.
            body = parse("def m; a || #{source} || b; end").ast&.body
            operand = body&.or_type? && body.lhs.source == "a || #{source}"
            operand ? " || #{source}" : " || (#{source})"
          end

          replaced = "#{receiver.source}.presence#{or_source}"
          require_parentheses?(node, or_source) ? "(#{replaced})" : replaced
        end

        sig { params(other: RuboCop::AST::SendNode).returns(T::Boolean) }
        def unparenthesised_call?(other)
          return false if !other.arguments? || other.parenthesized?

          return false if other.assignment?

          !other.operator_method? || other.loc?(:dot).present?
        end

        sig { params(node: RuboCop::AST::IfNode, or_source: T.nilable(String)).returns(T::Boolean) }
        def require_parentheses?(node, or_source)
          return false if or_source.nil? || (parent = node.parent).nil?
          return !parent.parenthesized? || parent.receiver.equal?(node) if parent.is_a?(RuboCop::AST::SendNode)

          parent.and_type?
        end
      end
    end
  end
end
