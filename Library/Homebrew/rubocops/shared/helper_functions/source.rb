# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    module HelperFunctions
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
        source_buffer(node).line_range(node.loc.line).begin_pos
      end

      # Returns the begin position of the node in source code.
      sig { params(node: RuboCop::AST::Node).returns(Integer) }
      def start_column(node)
        node_range(node).begin_pos
      end

      # Returns the line number of the node.
      sig { params(node: RuboCop::AST::Node).returns(Integer) }
      def line_number(node)
        node.loc.line
      end

      # Source buffer is required as an argument to report style violations.
      sig { params(node: RuboCop::AST::Node).returns(Parser::Source::Buffer) }
      def source_buffer(node)
        node_range(node).source_buffer
      end

      # Returns the range of the node in source code.
      sig { params(node: RuboCop::AST::Node).returns(Parser::Source::Range) }
      def node_range(node)
        node.source_range || raise("`#{node.type}` node has no source range!")
      end

      # Returns the string representation if node is of type str(plain) or dstr(interpolated) or const.
      sig { params(node: RuboCop::AST::Node, strip_dynamic: T::Boolean).returns(String) }
      def string_content(node, strip_dynamic: false)
        case node.type
        when :str
          node.str_content.to_s
        when :dstr
          content = ""
          node.each_child_node(:str, :begin) do |child|
            content += if child.begin_type?
              strip_dynamic ? "" : child.source.to_s
            else
              child.str_content.to_s
            end
          end
          content
        when :send
          send_node = T.cast(node, RuboCop::AST::SendNode)
          receiver = send_node.receiver
          if send_node.method?(:+) && receiver&.type?(:str, :dstr)
            content = string_content(receiver)
            arg = send_node.first_argument
            content += string_content(arg) if arg
            content
          else
            ""
          end
        when :const
          node.const_name.to_s
        when :sym
          node.children.first.to_s
        else
          ""
        end
      end

      sig { params(msg: String, block: T.nilable(T.proc.params(corrector: RuboCop::Cop::Corrector).void)).void }
      def problem(msg, &block)
        add_offense(@offensive_node || offensive_source_range, message: msg, &block)
      end

      # Returns the source range of the last `regex_match_group` match.
      sig { returns(Parser::Source::Range) }
      def offensive_source_range
        @offensive_source_range || raise("No offending node or source range has been set!")
      end

      # Returns all string nodes among the descendants of given node.
      sig { params(node: T.nilable(RuboCop::AST::Node)).returns(T::Array[RuboCop::AST::Node]) }
      def find_strings(node)
        return [] if node.nil?
        return [node] if node.str_type?

        node.each_descendant(:str).to_a
      end

      # Gets/sets the given node as the offending node when required in custom cops.
      sig { params(node: T.nilable(RuboCop::AST::Node)).returns(T.nilable(RuboCop::AST::Node)) }
      def offending_node(node = nil)
        return @offensive_node if node.nil?

        @offensive_node = node
      end

      # Returns the ending position of the node in source code.
      sig { params(node: RuboCop::AST::Node).returns(Integer) }
      def end_column(node)
        node_range(node).end_pos
      end
    end
  end
end
