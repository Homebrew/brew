# typed: strict
# frozen_string_literal: true

require "rubocops/extend/formula_cop"

module RuboCop
  module Cop
    module FormulaAudit
      # Audits `patch`es in formulae.
      class Patches < FormulaCop
        extend AutoCorrector

        # Keep in sync with `Patch::TYPES` in `Library/Homebrew/patch.rb`.
        PATCH_TYPES = [:unofficial, :backport, :cherry_pick].freeze

        sig { override.params(formula_nodes: FormulaNodes).void }
        def audit_formula(formula_nodes)
          node = formula_nodes.node
          source_buf = source_buffer(node)

          return if (body_node = formula_nodes.body_node).nil?

          external_patches = find_all_blocks(body_node, :patch)
          external_patches.each do |patch_block|
            find_every_method_call_by_name(patch_block, :url).each do |url_node|
              url_string = parameters(url_node).fetch(0)
              sha256_node = find_every_method_call_by_name(patch_block, :sha256).first
              sha256_string = parameters(sha256_node).first if sha256_node
              patch_problems(url_string, sha256_string)
            end
            find_every_method_call_by_name(patch_block, :resolves).each do |resolves_node|
              parameters(resolves_node).each { |arg| resolves_problems(arg) }
            end
            find_every_method_call_by_name(patch_block, :type).each do |type_node|
              parameters(type_node).each { |arg| type_problems(arg) }
            end
          end

          inline_patches = find_every_method_call_by_name(body_node, :patch)
          data_patches = inline_patches.select { |patch| patch_data?(patch) }
          patch_end_line_no = source_buf.source_lines.each_with_index.find do |line, index|
            line == "__END__" && index >= node.loc.last_line
          end&.last&.succ

          if patch_end_line_no.nil?
            data_patches.each do |patch|
              offending_node(patch)
              problem "Patch is missing `__END__`"
            end
          elsif data_patches.empty?
            offense_source_range = source_buf.line_range(patch_end_line_no)
            offending_node(node)
            add_offense(offense_source_range, message: "Patch is missing `patch :DATA`") do |corrector|
              # Prefer removing __END__ since this offense is usually hit while dropping old patch
              range = range_between(offense_source_range.begin_pos, source_buf.source_range.end_pos)
              corrector.replace(range_with_surrounding_space(range:, side: :left), "\n")
            end
          end

          patches_node = find_method_def(body_node, :patches)
          return if patches_node.nil?

          legacy_patches = find_strings(patches_node)
          problem "Use the `patch` DSL instead of defining a `patches` method"
          legacy_patches.each { |p| patch_problems(p, nil) }
        end

        def_node_search :patch_data?, <<~AST
          {(send nil? :patch (:sym :DATA) _?)
           (send nil? :patch (:sym _) (:sym :DATA))}
        AST
      end

      require_relative "patches/problems"
    end
  end
end
