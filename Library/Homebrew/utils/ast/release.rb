# typed: strict
# frozen_string_literal: true

module Utils
  module AST
    class CaskAST
      # Compare a prepared cask with the release edits allowed in its checkout.
      sig { params(original: String, proposed: String, version: String).returns(T::Boolean) }
      def self.valid_bump?(original, proposed, version:)
        checkout = new(original)
        proposal = new(proposed)
        # `brew audit --fix` may have corrected the minimum macOS version.
        minimum = proposal.depends_on_macos_value
        if minimum.is_a?(RuboCop::AST::SymbolNode) && !checkout.update_depends_on_macos_minimum!(minimum.value)
          return false
        end

        correct_artifact_case(checkout, proposal)

        checkout = new(checkout.process)
        [checkout, proposal].each(&:blank_bump_values!)
        # `brew bump-cask-pr` splits stanzas by architecture and `brew style --fix` merges and moves them,
        # so accept different source only if each architecture still evaluates the same statements.
        if checkout.process != proposal.process &&
           new(checkout.process).evaluated_statements != new(proposal.process).evaluated_statements
          return false
        end

        valid_release_changes?(version, checkout, proposal)
      end

      sig {
        params(version: String, checkout: CaskAST,
               proposal: CaskAST)
          .returns(T::Boolean)
      }
      private_class_method def self.valid_release_changes?(version, checkout, proposal)
        releases = ARCHES.keys.map do |arch|
          [checkout.evaluated_release_values(arch), proposal.evaluated_release_values(arch)]
        end
        # Checksums must not change without a version change.
        return false if releases.any? { |old, new| old != new && old.fetch(:version) == new.fetch(:version) }
        return false unless releases.flat_map { |_, new| new.fetch(:sha256) }.all?(/\A\h{64}\z/)

        require "livecheck/livecheck_version"

        livecheck_version = lambda do |value|
          Homebrew::Livecheck::LivecheckVersion.new(value.to_s.split(",").map { |part| Version.new(part) })
        end
        bumps = releases.flat_map { |old, new| old.fetch(:version).zip(new.fetch(:version)) }
                        .reject { |current, bump| current == bump }
        bumps.any? { |_, bump| bump == version } && bumps.all? do |current, bump|
          bump.to_s.match?(/\A[[:alnum:]][[:alnum:].,:+_-]*\z/) &&
            livecheck_version.call(bump) > livecheck_version.call(current)
        end
      end

      sig { params(checkout: CaskAST, proposal: CaskAST).void }
      private_class_method def self.correct_artifact_case(checkout, proposal)
        # `brew audit --fix` may also have corrected the case of artifacts.
        [:app, :binary, :installer, :pkg].each do |name|
          checkout.artifact_paths(name).zip(proposal.artifact_paths(name)).uniq.each do |current, corrected|
            next if corrected.nil? || current == corrected || !current.casecmp?(corrected)

            checkout.replace_stanza_value(name, current, corrected)
          end
        end
      end

      # The version and checksum strings evaluated on an architecture.
      sig { params(arch: Symbol).returns(T::Hash[Symbol, T::Array[String]]) }
      def evaluated_release_values(arch)
        other_blocks = [:on_arm, :on_intel] - [:"on_#{arch}"]
        calls = arch_nodes(arch).flat_map { |node| node.each_node(:send).to_a }.grep(SendNode).reject do |call|
          call.each_ancestor(:block).grep(BlockNode).any? { |block| other_blocks.include?(block.method_name) }
        end
        [:version, :sha256].to_h do |name|
          values = calls.select { |call| call.receiver.nil? && call.method?(name) }
                        .flat_map { |call| release_arguments(call, arch).map(&:last) }
          [name, values.filter_map(&:str_content)]
        end
      end

      # Blank the version and checksum strings replaced by a bump.
      sig { void }
      def blank_bump_values!
        [:version, :sha256].each do |name|
          values = stanzas(name).flat_map do |stanza|
            stanza.arguments.flat_map do |argument|
              argument.is_a?(RuboCop::AST::HashNode) ? argument.pairs.map(&:value) : [argument]
            end
          end.select(&:str_type?)
          values.each { |value| tree_rewriter.replace(value.source_range, '""') }
        end
      end

      private

      # The top-level statements for an architecture, including those in its `on_arm` or `on_intel` blocks.
      sig { params(arch: Symbol).returns(T::Array[Node]) }
      def arch_nodes(arch)
        body_children(cask_block.body).flat_map do |node|
          next [node] if !node.is_a?(BlockNode) || node.send_node.receiver ||
                         node.send_node.arguments.any? || node.arguments.any?

          case node.method_name
          when :"on_#{arch}" then body_children(node.body)
          when :on_arm, :on_intel then []
          else [node]
          end
        end
      end

      # The arguments of a `version` or `sha256` stanza with their keys, without those for the other architecture.
      sig { params(stanza: SendNode, arch: Symbol).returns(T::Array[[T.nilable(Node), Node]]) }
      def release_arguments(stanza, arch)
        arguments = stanza.arguments.flat_map do |argument|
          argument.is_a?(RuboCop::AST::HashNode) ? argument.children : [argument]
        end
        other_keys = ARCHES.except(arch).values.flatten
        arguments.filter_map do |argument|
          next [nil, argument] unless argument.is_a?(RuboCop::AST::PairNode)

          [argument.key, argument.value] unless other_keys.include?(literal_value(argument.key))
        end
      end
    end
  end
end
