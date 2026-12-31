# typed: strict
# frozen_string_literal: true

require "rubocops/extend/formula_cop"

module RuboCop
  module Cop
    module FormulaAudit
      # This cop audits the `bottle` block in formulae.
      class BottleFormat < FormulaCop
        extend AutoCorrector

        sig { override.params(formula_nodes: FormulaNodes).void }
        def audit_formula(formula_nodes)
          bottle_node = find_block(formula_nodes.body_node, :bottle)
          return if bottle_node.nil?

          sha256_nodes = find_method_calls_by_name(bottle_node.body, :sha256)
          cellar_node = find_node_method_by_name(bottle_node.body, :cellar)
          cellar_source = T.cast(cellar_node, T.nilable(RuboCop::AST::SendNode))&.first_argument&.source

          if sha256_nodes.present? && cellar_node.present?
            offending_node(cellar_node)
            problem "`cellar` should be a parameter to `sha256`" do |corrector|
              corrector.remove(range_by_whole_lines(cellar_node.source_range, include_final_newline: true))
            end
          end

          sha256_nodes.each do |sha256_node|
            sha256_hash = sha256_node.last_argument
            next unless sha256_hash.is_a?(RuboCop::AST::HashNode)

            sha256_pairs = sha256_hash.pairs
            next if sha256_pairs.count != 1

            sha256_pair = sha256_pairs.fetch(0)
            sha256_key = sha256_pair.key
            sha256_value = sha256_pair.value
            next unless sha256_value.is_a?(RuboCop::AST::SymbolNode)

            tag = sha256_value.value
            digest_source = sha256_key.source
            sha256_line = if cellar_source.present?
              "sha256 cellar: #{cellar_source}, #{tag}: #{digest_source}"
            else
              "sha256 #{tag}: #{digest_source}"
            end

            offending_node(sha256_node)
            problem "`sha256` should use new syntax" do |corrector|
              corrector.replace(sha256_node, sha256_line)
            end
          end
        end
      end

      # Audits the indentation of the bottle tags in the `bottle` block in formulae.
      class BottleTagIndentation < FormulaCop
        extend AutoCorrector

        sig { override.params(formula_nodes: FormulaNodes).void }
        def audit_formula(formula_nodes)
          bottle_node = find_block(formula_nodes.body_node, :bottle)
          return if bottle_node.nil?

          tag_pairs = find_method_calls_by_name(bottle_node.body, :sha256).filter_map do |sha256_node|
            sha256_hash = sha256_node.last_argument
            sha256_hash.pairs.last if sha256_hash.is_a?(RuboCop::AST::HashNode)
          end
          max_tag_column = tag_pairs.map { |pair| node_range(pair).column }.max.to_i

          tag_pairs.each do |hash|
            tag_column = node_range(hash).column
            next if tag_column == max_tag_column

            offending_node(hash)
            problem "Align bottle tags" do |corrector|
              new_line = (" " * (max_tag_column - tag_column)) + hash.source.to_s
              corrector.replace(hash, new_line)
            end
          end
        end
      end

      # This cop audits the indentation of the sha256 digests in the`bottle` block in formulae.
      class BottleDigestIndentation < FormulaCop
        extend AutoCorrector

        sig { override.params(formula_nodes: FormulaNodes).void }
        def audit_formula(formula_nodes)
          bottle_node = find_block(formula_nodes.body_node, :bottle)
          return if bottle_node.nil?

          digests = find_method_calls_by_name(bottle_node.body, :sha256).filter_map do |sha256_node|
            sha256_hash = sha256_node.last_argument
            sha256_hash.pairs.last&.value if sha256_hash.is_a?(RuboCop::AST::HashNode)
          end
          max_digest_column = digests.map { |digest| node_range(digest).column }.max.to_i

          digests.each do |hash|
            digest_column = node_range(hash).column
            next if digest_column == max_digest_column

            offending_node(hash)
            problem "Align bottle digests" do |corrector|
              new_line = (" " * (max_digest_column - digest_column)) + hash.source.to_s
              corrector.replace(hash, new_line)
            end
          end
        end
      end

      # This cop audits the order of the `bottle` block in formulae.
      class BottleOrder < FormulaCop
        extend AutoCorrector

        sig { override.params(formula_nodes: FormulaNodes).void }
        def audit_formula(formula_nodes)
          bottle_node = find_block(formula_nodes.body_node, :bottle)
          return if bottle_node.nil?

          non_sha256_nodes = []
          sha256_nodes = []

          body_children(bottle_node.body).each do |node|
            if node.is_a?(RuboCop::AST::SendNode) && node.method?(:sha256)
              sha256_nodes << node
            else
              non_sha256_nodes << node
            end
          end

          arm64_macos_nodes = []
          intel_macos_nodes = []
          arm64_linux_nodes = []
          intel_linux_nodes = []

          sha256_nodes.each do |node|
            version = sha256_bottle_tag node
            if version == :arm64_linux
              arm64_linux_nodes << node
            elsif version.to_s.start_with?("arm64")
              arm64_macos_nodes << node
            elsif version.to_s.end_with?("_linux")
              intel_linux_nodes << node
            else
              intel_macos_nodes << node
            end
          end

          sorted_nodes = arm64_macos_nodes + intel_macos_nodes + arm64_linux_nodes + intel_linux_nodes
          return if sha256_order(sha256_nodes) == sha256_order(sorted_nodes)

          offending_node(bottle_node)
          problem "ARM bottles should be listed before Intel bottles" do |corrector|
            lines = ["bottle do"]
            lines += non_sha256_nodes.map { |node| "    #{node.source}" }
            lines += arm64_macos_nodes.map { |node| "    #{node.source}" }
            lines += intel_macos_nodes.map { |node| "    #{node.source}" }
            lines += arm64_linux_nodes.map { |node| "    #{node.source}" }
            lines += intel_linux_nodes.map { |node| "    #{node.source}" }
            lines << "  end"
            corrector.replace(bottle_node, lines.join("\n"))
          end
        end

        sig { params(nodes: T::Array[RuboCop::AST::SendNode]).returns(T::Array[Symbol]) }
        def sha256_order(nodes)
          nodes.filter_map do |node|
            sha256_bottle_tag node
          end
        end

        sig { params(node: AST::SendNode).returns(T.nilable(Symbol)) }
        def sha256_bottle_tag(node)
          hash = node.last_argument
          return unless hash.is_a?(RuboCop::AST::HashNode)

          hash.pairs.last&.child_nodes.to_a.grep(RuboCop::AST::SymbolNode).first&.value
        end
      end
    end
  end
end
