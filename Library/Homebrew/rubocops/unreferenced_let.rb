# typed: strict
# frozen_string_literal: true

require "rubocop-rspec"

module RuboCop
  module Cop
    module Homebrew
      # Flags lazy `let` declarations whose name is never referenced. A lazy `let(:name) { ... }`
      # only runs when `name` is called, so an unreferenced one is dead code and is deleted.
      # Eager `let!` is out of scope: it runs for its side effect, so it cannot simply be deleted.
      #
      # Detection is per example group: a reference keeps a `let` alive only in its own, an enclosing
      # or a nested group, not a sibling. A name counts as referenced if it is called bare, appears as
      # a symbol other than the `let`'s own name argument or appears as a token inside a string. A
      # `let!` of the same name also counts, but a name inside the `let`'s own block does not.
      #
      # The cop prefers false negatives, so it never flags:
      # - a name also defined by a `subject` in the file
      # - a `let` inside a `shared_examples` or `shared_context` block
      # - a `let` in the lineage of an include such as `it_behaves_like` or `include_context`, if the
      #   project index shows a shared group or test helper in another file calling its name, or
      #   always without the project index
      # - a `let` the `:config` shared context reads by name, such as `cop_config`
      # - any `let` in a file that dispatches through a name it cannot resolve, e.g. `send("a_#{b}")`
      #
      # Commonly-named lets such as `let(:formula)` are rarely flagged, so this is not a complete
      # dead-`let` finder.
      #
      # ### Example
      #
      # ```ruby
      # # bad
      # let(:unused) { create(:thing) }
      #
      # # good
      # let(:thing) { create(:thing) }
      # it { expect(thing).to be_present }
      # ```
      class UnreferencedLet < ::RuboCop::Cop::RSpec::Base
        extend AutoCorrector
        include ProjectIndexHelp
        include RangeHelp

        FRAMEWORK_RESERVED_NAMES = [:cop_config, :other_cops, :cop_options, :gem_versions].freeze
        DYNAMIC_DISPATCH_METHODS = [:send, :public_send, :__send__, :try, :try!, :method, :public_method,
                                    :respond_to?].freeze
        IDENTIFIER_IN_STRING = /[A-Za-z_]\w*[!?]?/
        MSG = "Remove unreferenced `let(:%<name>s)` -- its name is never used, so the block never runs."
        RESTRICT_ON_SEND = [:let].freeze

        class << self
          # Scanned once per project index, not once per inspected file.
          sig { returns(T.nilable([Rubydex::Graph, T::Hash[String, T::Array[String]]])) }
          attr_accessor :cached_shared_code_call_paths
        end

        # @!method let_name(node)
        def_node_matcher :let_name, "(send nil? :let (sym $_) ...)"

        # @!method subject_name(node)
        def_node_matcher :subject_name, "(any_block (send nil? :subject (sym $_) ...) ...)"

        # @!method lazy_definition_argument?(node)
        def_node_matcher :lazy_definition_argument?, "^(send nil? {:let :subject} ...)"

        # Autocorrect re-inspects with the same cop instance, so drop the nodes of the previous parse.
        sig { void }
        def on_new_investigation
          super

          @dynamic_dispatch = @references = @subject_names = @include_calls = nil
        end

        # `let` has no receiver, so it is never a `csend` node.
        # rubocop:disable InternalAffairs/OnSendWithoutOnCSend
        sig { params(node: RuboCop::AST::SendNode).void }
        def on_send(node)
          name = let_name(node)
          block = node.block_node
          return if name.nil? || block.nil?
          return if FRAMEWORK_RESERVED_NAMES.include?(name) ||
                    dynamic_dispatch? ||
                    subject_names.include?(name) ||
                    block.each_ancestor(:any_block).any? { |ancestor| shared_group?(ancestor) }

          group = example_group_of(block)
          return if references.fetch(name, []).any? do |reference|
            reference.each_ancestor.none? { |ancestor| ancestor.equal?(block) } &&
            same_lineage?(example_group_of(reference), group)
          end
          return if called_from_included_group?(name, group)

          add_offense(node.loc.selector, message: format(MSG, name:)) do |corrector|
            sig_block = block.left_sibling
            first_node = if sig_block.is_a?(::RuboCop::AST::BlockNode) && sig_block.method?(:sig)
              sig_block
            else
              block
            end
            start_line = first_node.first_line
            while (comment = processed_source.comment_at_line(start_line - 1)) &&
                  begins_its_line?(comment.source_range) && !DirectiveComment.new(comment).start_with_marker?
              start_line -= 1
            end

            end_line = block.last_line
            above = first_node.left_sibling
            # Absorb the trailing blank unless it separates a now-final `let` or `subject` from what follows.
            if processed_source[end_line]&.blank? &&
               !((let?(above) || subject?(above)) && above.last_line == start_line - 1)
              end_line += 1
            end

            buffer = processed_source.buffer
            corrector.remove(range_by_whole_lines(
                               buffer.line_range(start_line).join(buffer.line_range(end_line)),
                               include_final_newline: true,
                             ))
          end
        end
        # rubocop:enable InternalAffairs/OnSendWithoutOnCSend
      end

      require_relative "unreferenced_let/references"
    end
  end
end
