# typed: strict
# frozen_string_literal: true

require "forwardable"

module RuboCop
  module Cask
    module AST
      # This class wraps the AST send/block node that encapsulates the method
      # call that comprises the stanza. It includes various helper methods to
      # aid cops in their analysis.
      class Stanza
        extend Forwardable

        sig {
          params(
            method_node:  T.any(RuboCop::AST::AsgnNode, RuboCop::AST::BlockNode, RuboCop::AST::SendNode),
            all_comments: T::Array[Parser::Source::Comment],
          ).void
        }
        def initialize(method_node, all_comments)
          @method_node = method_node
          @all_comments = all_comments
        end

        sig { returns(T.any(RuboCop::AST::AsgnNode, RuboCop::AST::BlockNode, RuboCop::AST::SendNode)) }
        attr_reader :method_node
        alias stanza_node method_node

        sig { returns(T::Array[Parser::Source::Comment]) }
        attr_reader :all_comments

        delegate [:arch_variable?, :system_variable?, :on_system_block?] => :stanza_node

        sig { returns(T.nilable(RuboCop::AST::Node)) }
        def parent_node = stanza_node.parent

        sig { returns(Parser::Source::Range) }
        def source_range
          stanza_node.location_expression
        end

        sig { returns(Parser::Source::Range) }
        def source_range_with_comments
          comments.reduce(source_range) do |range, comment|
            range.join(comment.source_range)
          end
        end

        sig { returns(String) }
        def source = source_range.source

        sig { returns(String) }
        def source_with_comments = source_range_with_comments.source

        sig { returns(Symbol) }
        def stanza_name
          return :on_arch_conditional if arch_variable?
          return :on_system_conditional if system_variable?

          T.cast(stanza_node, T.any(RuboCop::AST::BlockNode, RuboCop::AST::SendNode)).method_name
        end

        sig { returns(T.nilable(T::Array[Symbol])) }
        def stanza_group
          Constants::STANZA_GROUP_HASH[stanza_name]
        end

        sig { returns(T.nilable(Integer)) }
        def stanza_index
          Constants::STANZA_ORDER.index(stanza_name)
        end

        sig { params(other: Stanza).returns(T::Boolean) }
        def same_group?(other)
          stanza_group == other.stanza_group
        end

        sig { returns(T::Array[Parser::Source::Comment]) }
        def comments
          return @comments if @comments

          resolved_comments = stanza_node.each_node.reduce([]) do |comments, node|
            comments | comments_hash.fetch(node.loc, [])
          end
          @comments = T.let(resolved_comments, T.nilable(T::Array[Parser::Source::Comment]))
          resolved_comments
        end

        sig { returns(T::Hash[Parser::Source::Map, T::Array[Parser::Source::Comment]]) }
        def comments_hash
          @comments_hash ||= T.let(
            Parser::Source::Comment.associate_locations(stanza_node.parent, all_comments),
            T.nilable(T::Hash[Parser::Source::Map, T::Array[Parser::Source::Comment]]),
          )
        end

        sig { params(other: T.anything).returns(T::Boolean) }
        def ==(other)
          case other
          when Stanza then self.class == other.class && stanza_node == other.stanza_node
          else false
          end
        end
        alias eql? ==

        Constants::STANZA_ORDER.each do |stanza_name|
          class_eval <<-RUBY, __FILE__, __LINE__ + 1
            def #{stanza_name.to_s.chomp("!")}?               # def url?
              stanza_name == :#{stanza_name}                  #   stanza_name == :url
            end                                               # end
          RUBY
        end
      end
    end
  end
end
