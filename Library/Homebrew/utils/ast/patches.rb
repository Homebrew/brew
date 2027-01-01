# typed: strict
# frozen_string_literal: true

module Utils
  module AST
    class FormulaAST
      # Compare patch edits at their original positions in the two release templates.
      sig { params(proposal: FormulaAST).returns(T::Boolean) }
      def matches_patch_removals?(proposal)
        scopes = patches_by_scope
        return false if scopes.empty?

        candidates_by_scope = proposal.patches_by_scope
        removals = {}.compare_by_identity
        scopes.each do |scope, patches|
          candidates = candidates_by_scope.fetch(scope, []).map(&:source)
          unmatched = patches.reject do |patch|
            index = candidates.index(patch.source)
            candidates.delete_at(index) if index
          end
          unmatched.each do |patch|
            candidate = candidates.first
            if candidate && (branches = prepared_patch_branches(patch, candidate))
              candidates.shift
              removals[patch] = branches
            else
              removals[patch] = patches_for_removal(patch) { |_urls, branch| branch.equal?(patch) }
            end
          end
        end
        removed_urls = Set.new
        remove_patches do |patch|
          selected = removals.fetch(patch, [])
          next [] if selected.empty?

          patches_for_removal(patch) do |urls, branch|
            next false unless selected.any? { |node| node.equal?(branch) }

            removed_urls.merge(urls)
            true
          end
        end
        patches_included_in_release?(proposal, removed_urls)
      end

      protected

      # Only declarations retained in the release template separate neighbouring patches.
      sig { returns(T::Hash[[Integer, T::Array[String]], T::Array[BlockNode]]) }
      def patches_by_scope
        omitted = tree_rewriter.as_replacements.filter_map { |range, replacement| range if replacement.empty? }
        position = 0
        groups = {}
        scoped_nodes.each do |node|
          if node.is_a?(BlockNode)
            next if OnSystem::BLOCK_NAMES.include?(node.method_name)

            if node.method?(:patch)
              scope = [position, node.each_ancestor(:block).grep(BlockNode).map { |parent| parent.send_node.source }]
              (groups[scope] ||= []) << node
              next
            end
          end
          range = node.source_range
          position += 1 if omitted.none? { |removed| removed == range || removed.contains?(range) }
        end
        groups
      end

      private

      sig { params(proposal: Utils::AST::FormulaAST, removed_urls: T::Set[String]).returns(T::Boolean) }
      def patches_included_in_release?(proposal, removed_urls)
        return false if removed_urls.empty? || process != proposal.process

        source = proposal.stable_source
        return false unless source

        require "utils/github/patch_inclusion"

        inclusion = GitHub::PatchInclusion.new
        removed_urls.all? do |url|
          inclusion.removal_reason(url, source_url: source.to_s, tag: source.specs[:tag],
                                        revision: source.specs[:revision]).present?
        end
      end

      sig { params(patch: BlockNode, candidate: String).returns(T.nilable(T::Array[BlockNode])) }
      def prepared_patch_branches(patch, candidate)
        branches = patches_for_removal(patch) do |_urls, branch|
          branch.each_node(:block).none? { |part| candidate.include?(part.source.to_s) }
        end
        return if branches.empty? || branches.first.equal?(patch)

        remaining = patch.source.to_s.dup
        offset = node_range(patch).begin_pos
        branches.reverse_each do |branch|
          range = stanza_removal_range(branch, remove_leading_comments: true)
          remaining[(range.begin_pos - offset)...(range.end_pos - offset)] = ""
        end
        branches if remaining == candidate
      end
    end
  end
end
