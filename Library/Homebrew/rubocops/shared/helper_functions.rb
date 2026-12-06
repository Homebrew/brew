# typed: strict
# frozen_string_literal: true

require "rubocop"

module RuboCop
  module Cop
    # Helper functions for cops.
    module HelperFunctions
      include RangeHelp

      @processed_source = T.let(nil, T.nilable(RuboCop::ProcessedSource))
      @descendant_send_nodes = T.let(
        {}.compare_by_identity,
        T::Hash[RuboCop::AST::Node, T::Array[RuboCop::AST::SendNode]],
      )
      @descendant_send_nodes_by_method_name = T.let(
        {}.compare_by_identity,
        T::Hash[RuboCop::AST::Node, T::Hash[Symbol, T::Array[RuboCop::AST::SendNode]]],
      )

      sig {
        params(processed_source: RuboCop::ProcessedSource, node: RuboCop::AST::Node)
          .returns(T::Array[RuboCop::AST::SendNode])
      }
      def self.descendant_send_nodes(processed_source, node)
        unless @processed_source.equal?(processed_source)
          @processed_source = processed_source
          @descendant_send_nodes.clear
          @descendant_send_nodes_by_method_name.clear
        end

        @descendant_send_nodes[node] ||= node.each_descendant(:send).to_a
      end

      sig {
        params(processed_source: RuboCop::ProcessedSource, node: RuboCop::AST::Node)
          .returns(T::Hash[Symbol, T::Array[RuboCop::AST::SendNode]])
      }
      def self.descendant_send_nodes_by_method_name(processed_source, node)
        descendant_send_nodes(processed_source, node)
        @descendant_send_nodes_by_method_name[node] ||=
          @descendant_send_nodes.fetch(node).group_by(&:method_name)
      end

      # Checks for regex match of pattern in the node and
      # sets the appropriate instance variables to report the match.
      sig { params(node: RuboCop::AST::Node, pattern: T.any(Regexp, String)).returns(T.nilable(MatchData)) }
      def regex_match_group(node, pattern)
        string_repr = string_content(node).encode("UTF-8", invalid: :replace)
        match_object = string_repr.match(pattern)
        return unless match_object

        node_begin_pos = start_column(node)
        line_begin_pos = line_start_column(node)
        column = if node_begin_pos == line_begin_pos
          node_begin_pos + match_object.begin(0) - line_begin_pos
        else
          node_begin_pos + match_object.begin(0) - line_begin_pos + 1
        end
        @column = T.let(column, T.nilable(Integer))
        @length = T.let(match_object.to_s.length, T.nilable(Integer))
        @line_no = T.let(line_number(node), T.nilable(Integer))
        @source_buf = T.let(source_buffer(node), T.nilable(Parser::Source::Buffer))
        @offensive_node = T.let(node, T.nilable(RuboCop::AST::Node))
        offensive_source_range = source_range(@source_buf, @line_no, @column, @length)
        @offensive_source_range = T.let(offensive_source_range, T.nilable(Parser::Source::Range))
        match_object
      end

      # Returns the begin position of the node's line in source code.
      sig { params(node: RuboCop::AST::Node).returns(Integer) }
      def line_start_column(node)
        node.source_range.source_buffer.line_range(node.loc.line).begin_pos
      end

      # Returns the begin position of the node in source code.
      sig { params(node: RuboCop::AST::Node).returns(Integer) }
      def start_column(node)
        node.source_range.begin_pos
      end

      # Returns the line number of the node.
      sig { params(node: RuboCop::AST::Node).returns(Integer) }
      def line_number(node)
        node.loc.line
      end

      # Source buffer is required as an argument to report style violations.
      sig { params(node: RuboCop::AST::Node).returns(Parser::Source::Buffer) }
      def source_buffer(node)
        node.source_range.source_buffer
      end

      # Returns the string representation if node is of type str(plain) or dstr(interpolated) or const.
      sig { params(node: RuboCop::AST::Node, strip_dynamic: T::Boolean).returns(String) }
      def string_content(node, strip_dynamic: false)
        case node.type
        when :str
          node.str_content
        when :dstr
          content = ""
          node.each_child_node(:str, :begin) do |child|
            content += if child.begin_type?
              strip_dynamic ? "" : child.source
            else
              child.str_content
            end
          end
          content
        when :send
          send_node = T.cast(node, RuboCop::AST::SendNode)
          if send_node.method?(:+) && (send_node.receiver.str_type? || send_node.receiver.dstr_type?)
            content = string_content(node.receiver)
            arg = send_node.arguments.first
            content += string_content(arg) if arg
            content
          else
            ""
          end
        when :const
          node.const_name
        when :sym
          node.children.first.to_s
        else
          ""
        end
      end

      sig { params(msg: String, block: T.nilable(T.proc.params(corrector: RuboCop::Cop::Corrector).void)).void }
      def problem(msg, &block)
        add_offense(@offensive_node, message: msg, &block)
      end

      # Returns all string nodes among the descendants of given node.
      sig { params(node: T.nilable(RuboCop::AST::Node)).returns(T::Array[RuboCop::AST::Node]) }
      def find_strings(node)
        return [] if node.nil?
        return [node] if node.str_type?

        node.each_descendant(:str).to_a
      end

      # Returns method_node matching method_name.
      sig { params(node: T.nilable(RuboCop::AST::Node), method_name: Symbol).returns(T.nilable(RuboCop::AST::Node)) }
      def find_node_method_by_name(node, method_name)
        return if node.nil?

        node.each_child_node(:send) do |method_node|
          next if method_node.method_name != method_name

          @offensive_node = method_node
          return method_node
        end
        # If not found then, parent node becomes the offensive node
        @offensive_node = node.parent
        nil
      end

      # Gets/sets the given node as the offending node when required in custom cops.
      sig { params(node: T.nilable(RuboCop::AST::Node)).returns(T.nilable(RuboCop::AST::Node)) }
      def offending_node(node = nil)
        return @offensive_node if node.nil?

        @offensive_node = node
      end

      # Returns an array of method call nodes matching method_name inside node with depth first order (child nodes).
      sig {
        params(node: T.nilable(RuboCop::AST::Node), method_name: Symbol).returns(T::Array[RuboCop::AST::SendNode])
      }
      def find_method_calls_by_name(node, method_name)
        return [] if node.nil?

        nodes = node.each_child_node(:send).select { |method_node| method_name == method_node.method_name }

        # The top level node can be a method
        nodes << node if node.is_a?(RuboCop::AST::SendNode) && node.method_name == method_name

        nodes
      end

      # Returns an array of method call nodes matching method_name in every descendant of node.
      # Returns every method call if no method_name is passed.
      sig {
        params(node: T.nilable(RuboCop::AST::Node), method_name: T.nilable(Symbol))
          .returns(T::Array[RuboCop::AST::SendNode])
      }
      def find_every_method_call_by_name(node, method_name = nil)
        return [] if node.nil?
        return HelperFunctions.descendant_send_nodes(processed_source, node) if method_name.nil?

        HelperFunctions.descendant_send_nodes_by_method_name(processed_source, node).fetch(method_name, [])
      end

      # Returns array of function call nodes matching func_name in every descendant of node.
      #
      # - matches function call: `foo(*args, **kwargs)`
      # - does not match method calls: `foo.bar(*args, **kwargs)`
      # - returns every function call if no func_name is passed
      sig {
        params(node: T.nilable(RuboCop::AST::Node), func_name: T.nilable(Symbol))
          .returns(T::Array[T.any(RuboCop::AST::BlockNode, RuboCop::AST::SendNode)])
      }
      def find_every_func_call_by_name(node, func_name = nil)
        return [] if node.nil?

        nodes = if func_name.nil?
          HelperFunctions.descendant_send_nodes(processed_source, node)
        else
          HelperFunctions.descendant_send_nodes_by_method_name(processed_source, node).fetch(func_name, [])
        end
        nodes.select { |func_node| func_node.receiver.nil? }
      end

      # Given a method_name and arguments, yields to a block with
      # matching method passed as a parameter to the block.
      sig {
        params(
          node:        T.nilable(RuboCop::AST::Node),
          method_name: Symbol,
          args:        Object,
          _block:      T.nilable(T.proc.params(method: RuboCop::AST::SendNode).void),
        ).returns(T::Array[RuboCop::AST::SendNode])
      }
      def find_method_with_args(node, method_name, *args, &_block)
        methods = find_every_method_call_by_name(node, method_name)
        methods.each do |method|
          next unless parameters_passed?(method, args)
          return [] unless block_given?

          yield method
        end
      end

      # Matches a method with a receiver. Yields to a block with matching method node.
      #
      # ### Examples
      #
      # Match `Formula.factory(name)`.
      #
      # ```ruby
      # find_instance_method_call(node, "Formula", :factory)
      # ```
      #
      # Match `build.head?`.
      #
      # ```ruby
      # find_instance_method_call(node, :build, :head?)
      # ```
      sig {
        params(
          node:        T.nilable(RuboCop::AST::Node),
          instance:    T.any(String, Symbol),
          method_name: T.nilable(Symbol),
          _block:      T.nilable(T.proc.params(method: RuboCop::AST::SendNode).void),
        ).returns(T.anything)
      }
      def find_instance_method_call(node, instance, method_name, &_block)
        methods = find_every_method_call_by_name(node, method_name)
        methods.each do |method|
          next if method.receiver.nil?
          next if method.receiver.const_name != instance &&
                  !(method.receiver.send_type? && method.receiver.method_name == instance)

          @offensive_node = method
          return true unless block_given?

          yield method
        end
      end

      # Matches receiver part of method. Yields to a block with parent node of receiver.
      #
      # ### Example
      #
      # Match `ARGV.<whatever>()`.
      #
      # ```ruby
      # find_instance_call(node, "ARGV")
      # ```
      sig {
        params(
          node:   RuboCop::AST::Node,
          name:   String,
          _block: T.nilable(T.proc.params(method: RuboCop::AST::Node).void),
        ).returns(T.anything)
      }
      def find_instance_call(node, name, &_block)
        HelperFunctions.descendant_send_nodes(processed_source, node).each do |method_node|
          next if method_node.receiver.nil?
          next if method_node.receiver.const_name != name &&
                  !(method_node.receiver.send_type? && method_node.receiver.method_name == name)

          @offensive_node = method_node.receiver
          return true unless block_given?

          yield method_node
        end
      end

      # Find CONSTANTs in the source.
      # If block given, yield matching nodes.
      sig {
        params(
          node:       T.nilable(RuboCop::AST::Node),
          const_name: String,
          _block:     T.nilable(T.proc.params(const: RuboCop::AST::Node).void),
        ).returns(T.anything)
      }
      def find_const(node, const_name, &_block)
        return if node.nil?

        node.each_descendant(:const) do |const_node|
          next if const_node.const_name != const_name

          @offensive_node = const_node
          yield const_node if block_given?
          return true
        end
        nil
      end

      # To compare node with appropriate Ruby variable.
      sig { params(node: T.nilable(RuboCop::AST::Node), var: Object).returns(T::Boolean) }
      def node_equals?(node, var)
        return false unless node

        case var
        when Array
          return false if !node.array_type? || node.children.size != var.size

          node.children.zip(var).all? { |child, value| node_equals?(child, value) }
        when Hash
          return false if !node.hash_type? || node.children.size != var.size

          node.children.zip(var.to_a).all? do |pair, (key, value)|
            pair.pair_type? && node_equals?(pair.key, key) && node_equals?(pair.value, value)
          end
        when true then node.true_type?
        when false then node.false_type?
        when nil then node.nil_type?
        else node.is_a?(RuboCop::AST::BasicLiteralNode) && node.value.eql?(var)
        end
      end

      # Returns a block named block_name inside node.
      sig {
        params(node: T.nilable(RuboCop::AST::Node), block_name: Symbol).returns(T.nilable(RuboCop::AST::BlockNode))
      }
      def find_block(node, block_name)
        return if node.nil?

        node.each_child_node(:block) do |block_node|
          next if block_node.method_name != block_name

          @offensive_node = block_node
          return block_node
        end
        # If not found then, parent node becomes the offensive node
        @offensive_node = node.parent
        nil
      end

      # Returns an array of block nodes named block_name inside node.
      sig {
        params(node: T.nilable(RuboCop::AST::Node), block_name: Symbol).returns(T::Array[RuboCop::AST::BlockNode])
      }
      def find_blocks(node, block_name)
        return [] if node.nil?

        node.each_child_node(:block).select { |block_node| block_name == block_node.method_name }
      end

      # Returns an array of block nodes of any depth below node in AST.
      # If a block is given then yields matching block node to the block!
      sig {
        params(
          node:       T.nilable(RuboCop::AST::Node),
          block_name: Symbol,
          _block:     T.nilable(T.proc.params(block: RuboCop::AST::BlockNode).void),
        ).returns(T::Array[RuboCop::AST::BlockNode])
      }
      def find_all_blocks(node, block_name, &_block)
        return [] if node.nil?

        blocks = node.each_descendant(:block).select { |block_node| block_name == block_node.method_name }
        return blocks unless block_given?

        blocks.each do |block_node|
          offending_node(block_node)
          yield block_node
        end
      end

      # Returns a method definition node with method_name.
      # Returns first method def if method_name is nil.
      sig {
        params(node: T.nilable(RuboCop::AST::Node), method_name: T.nilable(Symbol))
          .returns(T.nilable(RuboCop::AST::Node))
      }
      def find_method_def(node, method_name = nil)
        return if node.nil?

        node.each_child_node(:def) do |def_node|
          def_method_name = method_name(def_node)
          next if method_name != def_method_name && method_name.present?

          @offensive_node = def_node
          return def_node
        end
        return if node.parent.nil?

        # If not found then, parent node becomes the offensive node
        @offensive_node = node.parent
        nil
      end

      # Check if a block method is called inside a block.
      sig { params(node: RuboCop::AST::BlockNode, method_name: Symbol).returns(T::Boolean) }
      def block_method_called_in_block?(node, method_name)
        node.body.each_child_node do |call_node|
          next if !call_node.block_type? && !call_node.send_type?
          next if call_node.method_name != method_name

          @offensive_node = call_node
          return true
        end
        false
      end

      # Check if method_name is called among the direct children nodes in the given node.
      # Check if the node itself is the method.
      sig { params(node: RuboCop::AST::Node, method_name: Symbol).returns(T::Boolean) }
      def method_called?(node, method_name)
        if node.is_a?(RuboCop::AST::SendNode) && node.method_name == method_name
          offending_node(node)
          return true
        end
        node.each_child_node(:send) do |call_node|
          next if call_node.method_name != method_name

          offending_node(call_node)
          return true
        end
        false
      end

      # Check if method_name is called among every descendant node of given node.
      sig { params(node: RuboCop::AST::Node, method_name: Symbol).returns(T::Boolean) }
      def method_called_ever?(node, method_name)
        call_node = HelperFunctions.descendant_send_nodes_by_method_name(processed_source, node)[method_name]&.first
        return false unless call_node

        @offensive_node = call_node
        true
      end

      # Checks for precedence; returns the first pair of precedence-violating nodes.
      sig {
        params(first_nodes: T::Array[RuboCop::AST::Node], next_nodes: T::Array[RuboCop::AST::Node])
          .returns(T.nilable([RuboCop::AST::Node, RuboCop::AST::Node]))
      }
      def check_precedence(first_nodes, next_nodes)
        next_nodes.each do |each_next_node|
          first_nodes.each do |each_first_node|
            return [each_first_node, each_next_node] if component_precedes?(each_first_node, each_next_node)
          end
        end
        nil
      end

      # If first node does not precede next_node, sets appropriate instance variables for reporting.
      sig { params(first_node: RuboCop::AST::Node, next_node: RuboCop::AST::Node).returns(T::Boolean) }
      def component_precedes?(first_node, next_node)
        return false if line_number(first_node) < line_number(next_node)

        @offensive_node = first_node
        true
      end

      # Check if negation is present in the given node.
      sig { params(node: RuboCop::AST::Node).returns(T::Boolean) }
      def expression_negated?(node)
        return false unless node.parent&.send_type?
        return false unless node.parent.method_name.equal?(:!)

        !!offending_node(node.parent)
      end

      # Returns the array of arguments of the method_node.
      sig { params(method_node: RuboCop::AST::Node).returns(T::Array[RuboCop::AST::Node]) }
      def parameters(method_node)
        if method_node.is_a?(RuboCop::AST::SendNode) || method_node.is_a?(RuboCop::AST::BlockNode)
          method_node.arguments
        else
          []
        end
      end

      # Returns true if the given parameters are present in method call
      # and sets the method call as the offending node.
      # Params can be string, symbol, array, hash, matching regex.
      sig { params(method_node: RuboCop::AST::Node, params: T::Array[Object]).returns(T::Boolean) }
      def parameters_passed?(method_node, params)
        method_params = parameters(method_node)
        @offensive_node = method_node
        params.all? do |given_param|
          method_params.any? do |method_param|
            if given_param.instance_of?(Regexp)
              regex_match_group(method_param, given_param)
            else
              node_equals?(method_param, given_param)
            end
          end
        end
      end

      # Returns the ending position of the node in source code.
      sig { params(node: RuboCop::AST::Node).returns(Integer) }
      def end_column(node)
        node.source_range.end_pos
      end

      # Returns the class node's name, or nil if not a class node.
      sig { params(node: RuboCop::AST::Node).returns(T.nilable(String)) }
      def class_name(node)
        @offensive_node = node
        node.const_name
      end

      # Returns the method name for a def node.
      sig { params(node: RuboCop::AST::Node).returns(T.nilable(Symbol)) }
      def method_name(node)
        node.children[0] if node.def_type?
      end

      # Returns printable component name.
      sig { params(component_node: RuboCop::AST::Node).returns(T.nilable(Symbol)) }
      def format_component(component_node)
        if component_node.is_a?(RuboCop::AST::SendNode) || component_node.is_a?(RuboCop::AST::BlockNode)
          component_node.method_name
        elsif component_node.def_type?
          method_name(component_node)
        end
      end
    end
  end
end
