# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    module FormulaAudit
      class ComponentsOrder
        sig { params(resource_block: RuboCop::AST::BlockNode).void }
        def check_resource_system_blocks(resource_block)
          on_system_blocks = on_system_methods.to_h do |on_method|
            [on_method, find_blocks(resource_block.body, on_method)]
          end
          return if on_system_blocks.values.all?(&:empty?)

          @offensive_node = resource_block

          on_system_bodies = T.let([], T::Array[[RuboCop::AST::BlockNode, RuboCop::AST::Node]])

          on_system_blocks.each_value do |blocks|
            blocks.each do |on_system_block|
              on_system_body = on_system_block.body
              branches = on_system_body.if_type? ? on_system_body.branches : [on_system_body]
              on_system_bodies += branches.map { |branch| [on_system_block, branch] }
            end
          end

          message = T.let(nil, T.nilable(String))
          allowed_methods = [
            [:url, :sha256],
            [:url, :mirror, :sha256],
            [:url, :version, :sha256],
            [:url, :mirror, :version, :sha256],
          ]
          minimum_methods = ::Utils::Text.to_sentence(allowed_methods.first.map { |m| "`#{m}`" })
          maximum_methods = ::Utils::Text.to_sentence(allowed_methods.last.map { |m| "`#{m}`" })

          on_system_bodies.each do |on_system_block, on_system_body|
            method_name = on_system_block.method_name
            child_nodes = on_system_body.begin_type? ? on_system_body.child_nodes : [on_system_body]
            if child_nodes.all? { |n| n.type?(:send, :block, :lvasgn) }
              method_names = child_nodes.filter_map do |node|
                next if node.lvasgn_type?
                next if node.method?(:patch)
                next if on_system_methods.include? node.method_name

                node.method_name
              end
              next if method_names.empty? || allowed_methods.include?(method_names)
            end
            offending_node(on_system_block)
            message = "`#{method_name}` blocks within `resource` blocks must contain at least " \
                      "#{minimum_methods} and at most #{maximum_methods} (in order)."
            break
          end

          if message
            problem message
            return
          end

          on_system_blocks.each do |on_method, blocks|
            next if blocks.length <= 1

            problem "There can only be one `#{on_method}` block in a resource block."
          end
        end

        sig {
          params(
            component_precedence_list: T::Array[T::Array[{ name: Symbol, type: Symbol }]],
            block:                     RuboCop::AST::BlockNode,
          ).void
        }
        def check_block_component_order(component_precedence_list, block)
          @present_components, offensive_node = check_order(component_precedence_list, block.body)
          component_problem(*offensive_node) if offensive_node
        end

        sig {
          params(
            component_precedence_list: T::Array[T::Array[{ name: Symbol, type: Symbol }]],
            on_system_block:           RuboCop::AST::BlockNode,
          ).void
        }
        def check_on_system_block_content(component_precedence_list, on_system_block)
          if on_system_block.body.block_type? && !on_system_methods.include?(on_system_block.body.method_name) &&
             !on_system_block.body.method?(:fails_with)
            offending_node(on_system_block)
            problem "Nest `#{on_system_block.method_name}` blocks inside `#{on_system_block.body.method_name}` " \
                    "blocks when there is only one inner block." do |corrector|
              original_source = on_system_block.source.split("\n")
              new_source = [original_source.second, original_source.first, *original_source.drop(2)]
              corrector.replace(on_system_block, new_source.join("\n"))
            end
          end
          on_system_allowed_methods = %w[
            livecheck
            keg_only
            disable!
            deprecate!
            depends_on
            conflicts_with
            fails_with
            resource
            patch
            pour_bottle?
          ]
          on_system_allowed_methods += on_system_methods.map(&:to_s)
          @present_components, offensive_node = check_order(component_precedence_list, on_system_block.body)
          component_problem(*offensive_node) if offensive_node
          child_nodes = on_system_block.body.begin_type? ? on_system_block.body.child_nodes : [on_system_block.body]
          child_nodes.each do |child|
            valid_node = depends_on_node?(child)
            # Check for RuboCop::AST::SendNode and RuboCop::AST::BlockNode instances
            # only, as we are checking the method_name for `patch`, `resource`, etc.
            method_type = child.type?(:send, :block)
            next unless method_type

            valid_node ||= on_system_allowed_methods.include? child.method_name.to_s

            @offensive_node = child
            next if valid_node

            allowed_methods = ::Utils::Text.to_sentence(on_system_allowed_methods.map { |m| "`#{m}`" })
            problem "`#{on_system_block.method_name}` cannot include `#{child.method_name}`. " \
                    "Only #{allowed_methods} are allowed."
          end
        end
      end
    end
  end
end
