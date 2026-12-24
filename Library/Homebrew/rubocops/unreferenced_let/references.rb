# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    module Homebrew
      class UnreferencedLet
        private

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
          return true unless project_index

          # The inspected file's index entries go stale as autocorrect edits it, so only its AST counts.
          shared_code_call_paths.fetch(name.to_s, []).any? { |path| !same_file?(path, processed_source.file_path) }
        end

        # Files of shared groups and `test/` helpers, the code that can call a `let`, by the names they call.
        sig { returns(T::Hash[String, T::Array[String]]) }
        def shared_code_call_paths
          cached = self.class.cached_shared_code_call_paths
          return cached[1] if cached && cached[0].equal?(project_index)

          call_paths = Hash.new { |hash, name| hash[name] = [] }
          project_index.documents.each do |document|
            calls = document.method_references.to_a
            path = calls.first&.location&.to_file_path
            names = calls.map(&:name).uniq
            next if path.nil? ||
                    ((path.end_with?("_spec.rb") || !path.include?("/test/")) &&
                     names.none? { |name| SharedGroups.all(name) })

            names.each { |name| call_paths[name] << path }
          end
          self.class.cached_shared_code_call_paths = [project_index, call_paths]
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
          @dynamic_dispatch = !ast.nil? && ast.each_node(:call).any? do |send_node|
            target = send_node.first_argument
            DYNAMIC_DISPATCH_METHODS.include?(send_node.method_name) && !target.nil? && !target.type?(:sym, :str)
          end
        end

        sig { returns(T::Hash[Symbol, T::Array[RuboCop::AST::Node]]) }
        def references
          return @references if @references

          by_name = Hash.new { |hash, name| hash[name] = [] }
          processed_source.ast&.each_node(:sym, :str, :call) do |node|
            if node.sym_type?
              by_name[node.value] << node unless lazy_definition_argument?(node)
            elsif node.str_type?
              # `scan` raises on invalid encoding, e.g. a deliberate bad-UTF-8 test fixture.
              if node.value.valid_encoding?
                node.value.scan(IDENTIFIER_IN_STRING) do |token|
                  by_name[token.to_sym] << node
                end
              end
            elsif (!node.receiver || node.receiver.self_type?) && !node.arguments?
              by_name[node.method_name] << node
            end
          end
          @references = T.let(by_name, T.nilable(T::Hash[Symbol, T::Array[RuboCop::AST::Node]]))
          by_name
        end
      end
    end
  end
end
