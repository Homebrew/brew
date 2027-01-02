# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    module Cask
      class OnSystemConditionals
        sig { override.params(cask_block: RuboCop::Cask::AST::CaskBlock).void }
        def on_cask(cask_block)
          @cask_block = T.let(cask_block, T.nilable(RuboCop::Cask::AST::CaskBlock))
          cask_body = cask_block.cask_body
          return if cask_body.nil?

          toplevel_stanzas.each do |stanza|
            next unless FLIGHT_STANZA_NAMES.include? stanza.stanza_name

            audit_on_system_blocks(stanza.stanza_node, stanza.stanza_name)
          end

          check_redundant_nested_blocks(cask_body)

          audit_arch_conditionals(cask_body, allowed_blocks: FLIGHT_STANZA_NAMES)
          audit_macos_version_conditionals(cask_body, recommend_on_system: false, allowed_blocks: FLIGHT_STANZA_NAMES)

          sha256_nodes = Hash.new { |hash, key| hash[key] = {} }
          sha256_on_arch_stanzas(cask_body) do |node, method, value|
            arch = method.to_s.delete_prefix("on_").to_sym
            sha256_nodes[node.parent][arch] = { node:, value: }
          end

          sha256_nodes.each_value do |nodes|
            next if !nodes.key?(:arm) || !nodes.key?(:intel)

            arm_value = nodes[:arm][:value].inspect
            intel_value = nodes[:intel][:value].inspect
            replacement_string = "sha256 arm: #{arm_value}, intel: #{intel_value}"
            combine_arch_stanzas(nodes[:arm][:node], nodes[:intel][:node], replacement_string,
                                 "Don't nest only the `sha256` stanzas in `on_intel` and `on_arm` blocks")
          end

          simplify_os_sha256_stanzas

          version_nodes = Hash.new { |hash, key| hash[key] = {} }
          version_and_sha256_on_arch_stanzas(cask_body) do |block_node, arch_method, version_value, sha256_value|
            arch = arch_method.to_s.delete_prefix("on_").to_sym
            version_nodes[block_node.parent][arch] = {
              node:          block_node,
              version_value:,
              sha256_value:,
            }
          end

          version_nodes.each_value do |nodes|
            next if !nodes.key?(:arm) || !nodes.key?(:intel)

            arm_version = nodes[:arm][:version_value]
            intel_version = nodes[:intel][:version_value]

            next if arm_version != intel_version

            arm_sha = nodes[:arm][:sha256_value]
            intel_sha = nodes[:intel][:sha256_value]
            arm_node = nodes[:arm][:node]
            intel_node = nodes[:intel][:node]

            indent = " " * arm_node.loc.column
            version_str = "version #{arm_version.inspect}"
            sha256_str = if arm_sha == intel_sha
              "sha256 #{arm_sha.inspect}"
            else
              "sha256 arm: #{arm_sha.inspect}, intel: #{intel_sha.inspect}"
            end
            replacement = "#{version_str}\n#{indent}#{sha256_str}"

            combine_arch_stanzas(arm_node, intel_node, replacement,
                                 "Don't nest identical `version` stanzas in `on_intel` and `on_arm` blocks")
          end

          audit_identical_checksums
        end

        private

        sig { params(cask_body: RuboCop::AST::Node).void }
        def check_redundant_nested_blocks(cask_body)
          cask_body.each_node(:block).grep(RuboCop::AST::BlockNode).each do |block_node|
            next unless cask_on_system_conditional_block?(block_node)

            method_node = block_node.method_node
            next unless block_node.each_ancestor(:block).any? do |ancestor|
              cask_on_system_conditional_block?(ancestor) && ancestor.method_node == method_node
            end

            add_offense(method_node, message: "Remove the redundant nested `#{method_node.source}` block.")
          end
        end

        sig { void }
        def audit_identical_checksums
          toplevel_stanzas.select { |stanza| stanza.stanza_name == :sha256 }.each do |stanza|
            sha256_node = stanza.stanza_node
            next if !sha256_node.is_a?(RuboCop::AST::SendNode) || sha256_node.arguments.count != 1

            hash_node = sha256_node.first_argument
            next unless hash_node.is_a?(RuboCop::AST::HashNode)

            values = checksums_by_arch(hash_node)

            arm_sha = values[:arm]
            intel_sha = values[:intel] || values[:x86_64]

            next unless arm_sha
            next unless intel_sha
            next if arm_sha != intel_sha

            if values.keys.intersect?([:arm64_linux, :x86_64_linux])
              next unless values.values.uniq.one?

              next unless linux_arches.all? do |arch|
                arm64 = arch == :arm64
                values.key?(arm64 ? :arm64_linux : :x86_64_linux)
              end
            end

            offending_node(sha256_node)
            problem "sha256 values for different architectures should not be identical."
          end
        end

        sig { params(arm: RuboCop::AST::Node, intel: RuboCop::AST::Node, replacement: String, message: String).void }
        def combine_arch_stanzas(arm, intel, replacement, message)
          offending_node(arm)
          if comments_in_node_ranges?(arm, intel)
            problem message
            return
          end

          problem message do |corrector|
            corrector.replace(arm, replacement)
            corrector.remove(range_by_whole_lines(intel.source_range, include_final_newline: true))
          end
        end

        sig { params(hash_node: RuboCop::AST::HashNode).returns(T::Hash[Symbol, String]) }
        def checksums_by_arch(hash_node)
          hash_node.pairs.filter_map do |pair|
            next unless (key = symbol_key(pair))
            next unless (value = pair.value.str_content)

            [key, value]
          end.to_h
        end
      end
    end
  end
end
