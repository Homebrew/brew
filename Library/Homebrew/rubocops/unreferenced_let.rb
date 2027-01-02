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

          add_offense(node.loc.selector || node, message: format(MSG, name:)) do |corrector|
            remove_let(corrector, block)
          end
        end
        # rubocop:enable InternalAffairs/OnSendWithoutOnCSend

        private

        sig { params(corrector: RuboCop::Cop::Corrector, block: RuboCop::AST::BlockNode).void }
        def remove_let(corrector, block)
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
          if processed_source.lines[end_line]&.blank? &&
             !(above.is_a?(RuboCop::AST::Node) && (let?(above) || subject?(above)) &&
               above.last_line == start_line - 1)
            end_line += 1
          end

          buffer = processed_source.buffer
          corrector.remove(range_by_whole_lines(
                             buffer.line_range(start_line).join(buffer.line_range(end_line)),
                             include_final_newline: true,
                           ))
        end

        # `nil` is file-wide: outside any group, or inside a shared group, which runs wherever included.
        sig { params(node: RuboCop::AST::Node).returns(T.nilable(RuboCop::AST::Node)) }
        def example_group_of(node)
          ancestors = node.each_ancestor(:any_block).to_a
          return if ancestors.any? { |ancestor| shared_group?(ancestor) }

          ancestors.find { |ancestor| example_group?(ancestor) }
        end

        sig { params(group: T.nilable(RuboCop::AST::Node), other: T.nilable(RuboCop::AST::Node)).returns(T::Boolean) }
        def same_lineage?(group, other)
          return true if group.nil? || other.nil? || group.equal?(other)

          group.each_ancestor.any? { |ancestor| ancestor.equal?(other) } ||
            other.each_ancestor.any? { |ancestor| ancestor.equal?(group) }
        end

        sig { params(name: Symbol, group: T.nilable(RuboCop::AST::Node)).returns(T::Boolean) }
        def called_from_included_group?(name, group)
          return false if include_calls.none? do |include_call|
            same_lineage?(example_group_of(include_call), group)
          end

          index = project_index
          return true unless index

          # The inspected file's index entries go stale as autocorrect edits it, so only its AST counts.
          shared_code_call_paths(index).fetch(name.to_s, []).any? do |path|
            !same_file?(path, processed_source.file_path)
          end
        end

        # Files of shared groups and `test/` helpers, the code that can call a `let`, by the names they call.
        sig { params(index: Rubydex::Graph).returns(T::Hash[String, T::Array[String]]) }
        def shared_code_call_paths(index)
          cached = self.class.cached_shared_code_call_paths
          return cached[1] if cached && cached[0].equal?(index)

          call_paths = Hash.new { |hash, name| hash[name] = [] }
          index.documents.each do |document|
            calls = document.method_references.to_a
            path = calls.first&.location&.to_file_path
            names = calls.map(&:name).uniq
            next if path.nil? ||
                    ((path.end_with?("_spec.rb") || !path.include?("/test/")) &&
                     names.none? { |name| SharedGroups.all(name) })

            names.each { |name| call_paths[name] << path }
          end
          self.class.cached_shared_code_call_paths = [index, call_paths]
          call_paths
        end

        sig { returns(T::Array[RuboCop::AST::Node]) }
        def include_calls
          return @include_calls if @include_calls

          calls = processed_source.ast&.each_node(:call)&.select { |node| include?(node) } || []
          @include_calls = T.let(calls, T.nilable(T::Array[RuboCop::AST::Node]))
          calls
        end

        sig { returns(T::Set[Symbol]) }
        def subject_names
          return @subject_names if @subject_names

          names = Set.new(processed_source.ast&.each_node(:any_block)&.filter_map { |node| subject_name(node) })
          @subject_names = T.let(names, T.nilable(T::Set[Symbol]))
          names
        end

        sig { returns(T::Boolean) }
        def dynamic_dispatch?
          @dynamic_dispatch = T.let(@dynamic_dispatch, T.nilable(T::Boolean))
          return @dynamic_dispatch unless @dynamic_dispatch.nil?

          ast = processed_source.ast
          @dynamic_dispatch = !ast.nil? && ast.each_node(:call).grep(RuboCop::AST::SendNode).any? do |send_node|
            target = send_node.first_argument
            DYNAMIC_DISPATCH_METHODS.include?(send_node.method_name) && !target.nil? && !target.type?(:sym, :str)
          end
        end

        sig { returns(T::Hash[Symbol, T::Array[RuboCop::AST::Node]]) }
        def references
          return @references if @references

          by_name = Hash.new { |hash, name| hash[name] = [] }
          processed_source.ast&.each_node(:sym, :str, :call) do |node|
            case node
            when RuboCop::AST::SymbolNode
              by_name[node.value] << node unless lazy_definition_argument?(node)
            when RuboCop::AST::StrNode
              # `scan` raises on invalid encoding, e.g. a deliberate bad-UTF-8 test fixture.
              text = node.str_content.to_s
              if text.valid_encoding?
                text.scan(IDENTIFIER_IN_STRING) do |token|
                  by_name[token.to_sym] << node
                end
              end
            when RuboCop::AST::SendNode
              receiver = node.receiver
              by_name[node.method_name] << node if (!receiver || receiver.self_type?) && !node.arguments?
            end
          end
          @references = T.let(by_name, T.nilable(T::Hash[Symbol, T::Array[RuboCop::AST::Node]]))
          by_name
        end
      end
    end
  end
end
