# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    module OnSystemConditionalsHelper
      sig { params(body_node: RuboCop::AST::Node, parent_name: Symbol).void }
      def audit_on_system_blocks(body_node, parent_name)
        return unless body_node.source.include?("on_")

        parent_string = if body_node.def_type?
          "def #{parent_name}"
        else
          "#{parent_name} do"
        end

        ON_SYSTEM_OPTIONS.each do |on_system_option|
          on_system_method = :"on_#{on_system_option}"
          if_statement_string = if ARCH_OPTIONS.include?(on_system_option)
            "if Hardware::CPU.#{on_system_option}?"
          elsif BASE_OS_OPTIONS.include?(on_system_option)
            os_name = if on_system_option == :macos
              "mac"
            else
              "linux"
            end
            "if OS.#{os_name}?"
          elsif on_system_option == :system
            "if OS.linux? || MacOS.version"
          else
            "if MacOS.version"
          end

          find_every_method_call_by_name(body_node, on_system_method).each do |on_system_node|
            check_system_call(on_system_node, on_system_option, parent_string, if_statement_string)
          end
        end
      end

      private

      sig {
        params(on_system_node: RuboCop::AST::SendNode, on_system_option: Symbol, parent_string: String,
               if_statement_string: String)
          .void
      }
      def check_system_call(on_system_node, on_system_option, parent_string, if_statement_string)
        if_conditional = ""
        if MACOS_VERSION_OPTIONS.include? on_system_option
          on_macos_version_method_call(on_system_node,
                                       on_method: on_system_node.method_name) do |on_method_parameters|
            if on_method_parameters.empty?
              if_conditional = " == :#{on_system_option}"
            else
              if_condition_operator = MACOS_VERSION_CONDITIONALS.key(on_method_parameters.first)
              if_conditional = " #{if_condition_operator} :#{on_system_option}"
            end
          end
        elsif on_system_option == :system
          on_system_method_call(on_system_node) do |macos_symbol|
            base_os, condition = macos_symbol.to_s.split(/_(?=or_)/).map(&:to_sym)
            if_condition_operator = MACOS_VERSION_CONDITIONALS.key(condition)
            if_conditional = " #{if_condition_operator} :#{base_os}"
          end
        end

        @offensive_node = on_system_node
        problem "Instead of using `#{on_system_node.source}` in `#{parent_string}`, " \
                "use `#{if_statement_string}#{if_conditional}`." do |corrector|
          block_node = @offensive_node.parent
          next if block_node.type != :block

          # TODO: could fix corrector to handle this but punting for now.
          next if block_node.single_line?

          source_range = @offensive_node.source_range.join(@offensive_node.parent.loc.begin)
          corrector.replace(source_range, "#{if_statement_string}#{if_conditional}")
        end
      end

      sig {
        params(
          node: RuboCop::AST::Node, allowed_methods: T::Array[Symbol],
          allowed_blocks: T::Array[Symbol]
        ).returns(T::Boolean)
      }
      def node_is_allowed?(node, allowed_methods: [], allowed_blocks: [])
        node.each_ancestor.any? do |ancestor|
          case ancestor.type
          when :def
            allowed_methods.include?(ancestor.method_name)
          when :block
            allowed_blocks.include?(ancestor.method_name)
          else
            false
          end
        end
      end
    end
  end
end
