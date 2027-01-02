# typed: strict
# frozen_string_literal: true

module Utils
  module AST
    class FormulaAST
      # Compare a prepared formula with the release edits allowed in its checkout.
      sig { params(original: String, proposed: String, version: T.nilable(String)).returns(T::Boolean) }
      def self.valid_bump?(original, proposed, version: nil)
        checkout = new(original)
        proposal = new(proposed)
        if version
          current = checkout.stable_version
          return false if !current || proposal.stable_version != version
          return false if Version.new(version) <= Version.new(current)
        end

        return true if checkout.bump_template(proposal) == proposal.bump_template(proposal)

        checkout.matches_patch_removals?(proposal)
      end

      # Keep executable source intact while comparing release declarations.
      sig { params(proposal: FormulaAST).returns(String) }
      def bump_template(proposal)
        normalise_mirrors(proposal)

        nodes = children.dup
        while (node = nodes.shift)
          case node
          when BlockNode
            next if node.send_node.receiver || node.arguments.children.present?

            if [:stable, *OnSystem::BLOCK_NAMES].include?(node.method_name)
              nodes.concat(body_children(node.body))
              next
            end
            next unless node.method?(:resource)

            statements = body_children(node.body)
            version = statements.grep(SendNode).find do |call|
              call.method?(:version) && call.receiver.nil? && call.arguments.one? && call.arguments.fetch(0).str_type?
            end
            # PyPI regenerates the resource with just its URL and checksum.
            source = node.source.to_s
            source = source.sub(/^ +#{Regexp.escape(version.source.to_s)}\n/, "") if version
            if PYPI_RESOURCE.match?(source)
              remove_stanza_node(node)
            else
              nodes.concat(statements)
            end
          when SendNode
            next if node.receiver

            normalise_bump_stanza(node)
          end
        end
        process
      end

      protected

      sig { returns(T::Array[String]) }
      def retained_mirror_origins
        mirrors = stable_mirror_origins
        if mirrors.one?
          urls = stable_children.grep(SendNode).select { |call| call.receiver.nil? && call.method?(:url) }
          source = urls.fetch(0).first_argument&.str_content if urls.one?
          mirror = mirrors.fetch(0).first.first_argument&.str_content
          return [] if source && mirror && URL.automatic_mirror(source) == mirror
        end
        mirrors.map(&:last)
      end

      sig { returns(T::Array[[SendNode, String]]) }
      def stable_mirror_origins
        stable_children.grep(SendNode).filter_map do |node|
          next if node.receiver || !node.method?(:mirror) || !node.arguments.one?

          value = node.arguments.fetch(0)
          [node, value.str_content&.slice(BUMP_URL_ORIGIN) || node.source.to_s]
        end
      end

      private

      sig { params(proposal: Utils::AST::FormulaAST).void }
      def normalise_mirrors(proposal)
        if (mirrors = stable_mirror_origins).present?
          retained = proposal.retained_mirror_origins
          mirrors.each do |node, origin|
            if retained.first == origin
              retained.shift
            else
              remove_stanza_node(node)
            end
          end
        end
      end

      sig { params(node: SendNode).void }
      def normalise_bump_stanza(node)
        value = node.first_argument
        if node.arguments.one? && ((node.method?(:revision) && value&.int_type?) ||
           ([:sha256, :version].include?(node.method_name) && value&.str_type?))
          remove_stanza_node(node)
        elsif [:url, :mirror].include?(node.method_name) && value&.str_type?
          origin = value.str_content&.slice(BUMP_URL_ORIGIN)
          tree_rewriter.replace(value.source_range, origin.inspect) if origin
          normalise_bump_options(node)
        end
      end

      sig { params(node: RuboCop::AST::SendNode).void }
      def normalise_bump_options(node)
        node.arguments.grep(RuboCop::AST::HashNode).each do |options|
          options.pairs.each do |pair|
            next if [:tag, :revision].exclude?(literal_value(pair.key)) || !pair.value.str_type?

            tree_rewriter.replace(pair.value.source_range, '""')
          end
        end
      end
    end
  end
end
