# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    # Makes RuboCop's own cops move a method's `sig` with it when autocorrecting.
    module AttachedSigs
      sig { params(node: RuboCop::AST::Node).returns(T.nilable(RuboCop::AST::Node)) }
      def attached_sig(node)
        sibling = node.left_sibling
        sibling if sibling.is_a?(RuboCop::AST::BlockNode) && sibling.method?(:sig)
      end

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
            # The `sig` is above the modifier in e.g. `private def foo`.
            [attached_sig(def_node) || attached_sig(node), def_node].compact.map do |statement|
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
          return super if node.is_a?(RuboCop::AST::SendNode) && !node.first_argument&.any_def_type?

          node.each_node.reduce(super) do |range, child|
            ranges = processed_source.ast_with_comments[child].map(&:source_range)
            ranges << child.loc.heredoc_end if child.any_str_type? && child.heredoc?
            ranges.reduce(range) { |result, other| add_range(result, other) }
          end
        end
      end

      module ClassStructure
        extend T::Helpers
        include AttachedSigs

        requires_ancestor { Layout::ClassStructure }

        # RuboCop only checks classes.
        sig { params(node: RuboCop::AST::ModuleNode).void }
        def on_module(node) = on_class(node)

        private

        sig {
          params(corrector: Corrector, node: RuboCop::AST::Node, collapsing_nodes: T::Set[RuboCop::AST::Node]).void
        }
        def autocorrect(corrector, node, collapsing_nodes)
          if moved_group(node).any?
            # `Layout/EmptyLineBetweenDefs` does not add this if there is a `sig` between the methods.
            corrector.insert_before(source_range_with_comment(insertion_anchor(node)), "\n")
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
      # rubocop:enable Lint/UnusedPrivateMethod
    end
  end
end

RuboCop::Cop::Style::AccessModifierDeclarations.prepend(RuboCop::Cop::AttachedSigs::AccessModifierDeclarations)
RuboCop::Cop::Layout::ClassStructure.prepend(RuboCop::Cop::AttachedSigs::ClassStructure)
