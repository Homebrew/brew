# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    module Homebrew
      # Checks that `private_class_method` is used inline with the class method that it makes private,
      # so that its visibility can be seen where it is defined.
      #
      # Methods without a `def self.` in the same class or module are allowed, e.g. inherited methods.
      #
      # ### Example
      #
      # ```ruby
      # # bad
      # def self.foo; end
      # private_class_method :foo
      #
      # # good
      # private_class_method def self.foo; end
      # ```
      class InlinePrivateClassMethod < Base
        include RangeHelp
        extend AutoCorrector

        MSG = "Use `private_class_method` inline, e.g. `private_class_method def self.foo`."
        RESTRICT_ON_SEND = [:private_class_method].freeze

        # `private_class_method` is private, so it cannot be called with `&.`.
        # rubocop:disable InternalAffairs/OnSendWithoutOnCSend
        sig { params(node: RuboCop::AST::SendNode).void }
        def on_send(node)
          names = node.arguments.grep(RuboCop::AST::SymbolNode).map(&:value)
          definitions = node.parent&.each_child_node(:defs)&.select do |definition|
            definition.receiver.self_type? && names.include?(definition.method_name)
          end
          return if definitions.blank?

          add_offense(node) do |corrector|
            next if definitions.length != node.arguments.length

            definitions.each { |definition| corrector.insert_before(definition, "private_class_method ") }
            corrector.remove(range_by_whole_lines(node.source_range, include_final_newline: true))
          end
        end
        # rubocop:enable InternalAffairs/OnSendWithoutOnCSend
      end
    end
  end
end
