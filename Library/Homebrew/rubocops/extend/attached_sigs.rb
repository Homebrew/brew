# typed: strict
# frozen_string_literal: true

require "rubocop-rspec"

module RuboCop
  module Cop
    # Makes RuboCop's own cops keep a method's `sig` with it.
    module AttachedSigs
      sig { params(node: RuboCop::AST::Node).returns(T.nilable(RuboCop::AST::Node)) }
      def attached_sig(node)
        parent = node.parent
        # The `sig` is above the modifier in e.g. `private def foo`.
        node = parent if parent.is_a?(RuboCop::AST::SendNode) && parent.non_bare_access_modifier?
        sibling = node.left_sibling
        sibling if sibling.is_a?(RuboCop::AST::Node) && sig?(sibling)
      end

      sig { params(node: RuboCop::AST::Node).returns(T::Boolean) }
      def sig?(node) = node.is_a?(RuboCop::AST::BlockNode) && node.method?(:sig)

      # These override private methods of the cops that they are prepended to.
      # rubocop:disable Lint/UnusedPrivateMethod
      module AccessModifierDeclarations
        extend T::Helpers
        include AttachedSigs

        requires_ancestor { Style::AccessModifierDeclarations }

        private

        # `Style/ModuleFunction` forbids the bare form, so accept `module_function def foo`.
        sig { params(node: RuboCop::AST::SendNode).returns(T::Boolean) }
        def allowed?(node) = node.method?(:module_function) || !!super

        sig { params(node: RuboCop::AST::SendNode, def_nodes: T::Array[RuboCop::AST::Node]).returns(String) }
        def def_source(node, def_nodes)
          indentation = " " * node.loc.column
          definitions = def_nodes.map do |def_node|
            [attached_sig(def_node), def_node].compact.map do |statement|
              source = range_with_comments(statement).source
              "#{indentation}#{source}"
            end.join("\n")
          end
          [super(node, []), definitions.join("\n\n")].reject(&:empty?).join("\n")
        end

        sig { params(corrector: Corrector, nodes: RuboCop::AST::Node).void }
        def remove_nodes(corrector, *nodes)
          super(corrector, *nodes.flat_map { |node| [attached_sig(node), node].compact })
        end

        sig { params(node: RuboCop::AST::Node).returns(T::Boolean) }
        def on_own_lines?(node)
          range = range_with_comments(node)
          range_by_whole_lines(range).source.strip == range.source
        end

        # Include trailing comments and heredocs so that they are copied and removed with a method.
        sig { params(node: RuboCop::AST::Node).returns(Parser::Source::Range) }
        def range_with_comments(node)
          # The comments on e.g. `private :foo` are not copied so must not be removed.
          return super if node.is_a?(RuboCop::AST::SendNode) && !node.def_modifier?

          comments = processed_source.each_comment_in_lines(node.first_line..node.last_line).map(&:source_range)
          heredoc_ends = node.each_node(:any_str).map(&:loc).grep(::Parser::Source::Map::Heredoc).map(&:heredoc_end)
          [*comments, *heredoc_ends].reduce(super) { |result, range| add_range(result, range) }
        end
      end

      module ClassStructure
        extend T::Helpers
        include AttachedSigs

        requires_ancestor { Layout::ClassStructure }

        private

        sig {
          params(corrector: Corrector, node: RuboCop::AST::Node, collapsing_nodes: T::Set[RuboCop::AST::Node]).void
        }
        def autocorrect(corrector, node, collapsing_nodes)
          if moved_group(node).any? && (anchor = insertion_anchor(node))
            # `Layout/EmptyLineBetweenDefs` does not add this between one-line methods.
            corrector.insert_before(source_range_with_comment(anchor), "\n")
          end
          super
        end

        # Insert above e.g. `private` rather than between it and the first method in its section.
        sig { params(node: RuboCop::AST::Node).returns(T.nilable(RuboCop::AST::Node)) }
        def insertion_anchor(node)
          return unless (anchor = super)

          preceding = movable_span(node).take_while { |sibling| !sibling.equal?(anchor) }
          preceding.rfind do |sibling|
            sibling.is_a?(RuboCop::AST::SendNode) && sibling.bare_access_modifier?
          end || anchor
        end

        sig { params(node: RuboCop::AST::Node).returns(Integer) }
        def begin_pos_with_comment(node) = super(attached_sig(node) || node)
      end

      module ClassMethodsDefinitions
        extend T::Helpers
        include AttachedSigs

        requires_ancestor { Style::ClassMethodsDefinitions }

        private

        sig { params(node: RuboCop::AST::Node).returns(Integer) }
        def begin_pos_with_comment(node) = super(attached_sig(node) || node)

        sig { params(node: RuboCop::AST::SelfClassNode).returns(T::Boolean) }
        def sclass_only_has_methods?(node)
          super || node.body&.each_child_node&.all? { |child| child.def_type? || sig?(child) } || false
        end
      end

      module EmptyLineBetweenDefs
        extend T::Helpers
        include AttachedSigs

        requires_ancestor { Layout::EmptyLineBetweenDefs }

        sig { params(node: RuboCop::AST::Node).void }
        def on_begin(node)
          super
          node.child_nodes.each_cons(3) do |previous, sig, definition|
            next if !sig || !sig?(sig) || !candidate?(previous) || !candidate?(definition)

            check_defs([previous, definition])
          end
        end
      end

      module RemovedSig
        extend T::Helpers
        include AttachedSigs
        include RangeHelp

        requires_ancestor { Base }

        sig { params(corrector: Corrector, node: RuboCop::AST::Node).void }
        def remove_attached_sig(corrector, node)
          return if (range = node.source_range).nil? || (sig_range = attached_sig(node)&.source_range).nil?

          sig_range = range_with_surrounding_space(sig_range, side: :left, newlines: false)
          corrector.remove(sig_range.join(range.begin))
        end
      end

      module RemovedMethod
        include RemovedSig

        sig {
          params(node: RuboCop::AST::Node, options: T.nilable(T.any(String, Symbol)),
                 _block: T.proc.params(corrector: Corrector).void).void
        }
        def add_offense(node, **options, &_block)
          super do |corrector|
            yield corrector
            remove_attached_sig(corrector, node)
          end
        end
      end

      module BisectedAttrAccessor
        include RemovedSig

        private

        sig {
          params(corrector: Corrector, macro: Style::BisectedAttrAccessor::Macro, node: RuboCop::AST::Node,
                 range: Parser::Source::Range).void
        }
        def correct_writer(corrector, macro, node, range)
          super
          remove_attached_sig(corrector, node) if macro.all_bisected?
        end
      end

      module ScatteredLet
        extend T::Helpers
        include AttachedSigs

        requires_ancestor { RSpec::ScatteredLet }

        private

        # Overridden as the original only allows a `let` directly after another.
        sig { params(body: RuboCop::AST::Node).void }
        def check_let_declarations(body)
          nodes = body.each_child_node.reject { |node| sig?(node) }.drop_while { |node| !let?(node) }
          grouped = nodes.take_while { |node| let?(node) }
          nodes.drop(grouped.size).each do |node|
            next unless let?(node)

            add_offense(node) { |corrector| autocorrect(corrector, node, grouped.last) }
          end
        end
      end

      # Used by `RSpec/LeadingSubject`, `RSpec/LetBeforeExamples` and `RSpec/ScatteredLet`.
      module MoveNode
        extend T::Helpers
        include AttachedSigs

        requires_ancestor { ::RuboCop::RSpec::Corrector::MoveNode }

        sig { params(other: RuboCop::AST::Node).void }
        def move_before(other) = super(attached_sig(other) || other)

        sig { params(node: RuboCop::AST::Node).returns(Parser::Source::Range) }
        def begin_pos_with_comment(node) = super(attached_sig(node) || node)

        private

        sig { params(node: RuboCop::AST::Node).returns(String) }
        def source(node) = attached_sig(node) ? "\n#{super}" : super
      end
      # rubocop:enable Lint/UnusedPrivateMethod
    end
  end
end

RuboCop::Cop::Layout::ClassStructure.prepend(RuboCop::Cop::AttachedSigs::ClassStructure)
RuboCop::Cop::Layout::EmptyLineBetweenDefs.prepend(RuboCop::Cop::AttachedSigs::EmptyLineBetweenDefs)
RuboCop::Cop::Lint::UselessMethodDefinition.prepend(RuboCop::Cop::AttachedSigs::RemovedMethod)
RuboCop::Cop::RSpec::ScatteredLet.prepend(RuboCop::Cop::AttachedSigs::ScatteredLet)
RuboCop::Cop::Style::AccessModifierDeclarations.prepend(RuboCop::Cop::AttachedSigs::AccessModifierDeclarations)
RuboCop::Cop::Style::BisectedAttrAccessor.prepend(RuboCop::Cop::AttachedSigs::BisectedAttrAccessor)
RuboCop::Cop::Style::ClassMethodsDefinitions.prepend(RuboCop::Cop::AttachedSigs::ClassMethodsDefinitions)
RuboCop::Cop::Style::RedundantInitialize.prepend(RuboCop::Cop::AttachedSigs::RemovedMethod)
RuboCop::RSpec::Corrector::MoveNode.prepend(RuboCop::Cop::AttachedSigs::MoveNode)
