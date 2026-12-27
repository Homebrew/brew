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

          cask_body.each_node(:block) do |block_node|
            next unless cask_on_system_conditional_block?(block_node)

            method_node = block_node.method_node
            next unless block_node.each_ancestor(:block).any? do |ancestor|
              cask_on_system_conditional_block?(ancestor) && ancestor.method_node == method_node
            end

            add_offense(method_node, message: "Remove the redundant nested `#{method_node.source}` block.")
          end

          audit_arch_conditionals(cask_body, allowed_blocks: FLIGHT_STANZA_NAMES)
          audit_macos_version_conditionals(cask_body, recommend_on_system: false, allowed_blocks: FLIGHT_STANZA_NAMES)

          sha256_nodes = Hash.new { |hash, key| hash[key] = {} }
          sha256_on_arch_stanzas(cask_body) do |node, method, value|
            arch = method.to_s.delete_prefix("on_").to_sym
            sha256_nodes[node.parent][arch] = { node:, value: }
          end

          sha256_nodes.each_value do |nodes|
            next if !nodes.key?(:arm) || !nodes.key?(:intel)

            offending_node(nodes[:arm][:node])
            arm_value = nodes[:arm][:value].inspect
            intel_value = nodes[:intel][:value].inspect
            replacement_string = "sha256 arm: #{arm_value}, intel: #{intel_value}"
            if comments_in_node_ranges?(nodes[:arm][:node], nodes[:intel][:node])
              problem "Don't nest only the `sha256` stanzas in `on_intel` and `on_arm` blocks"
              next
            end

            problem "Don't nest only the `sha256` stanzas in `on_intel` and `on_arm` blocks" do |corrector|
              corrector.replace(nodes[:arm][:node], replacement_string)
              corrector.remove(range_by_whole_lines(nodes[:intel][:node].source_range, include_final_newline: true))
            end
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

            offending_node(arm_node)
            if comments_in_node_ranges?(arm_node, intel_node)
              problem "Don't nest identical `version` stanzas in `on_intel` and `on_arm` blocks"
              next
            end

            problem "Don't nest identical `version` stanzas in `on_intel` and `on_arm` blocks" do |corrector|
              corrector.replace(arm_node, replacement)
              corrector.remove(range_by_whole_lines(intel_node.source_range, include_final_newline: true))
            end
          end

          toplevel_stanzas.select { |stanza| stanza.stanza_name == :sha256 }.each do |stanza|
            sha256_node = stanza.stanza_node
            next if !sha256_node.is_a?(RuboCop::AST::SendNode) || sha256_node.arguments.count != 1

            hash_node = sha256_node.first_argument
            next unless hash_node.is_a?(RuboCop::AST::HashNode)

            values = hash_node.pairs.filter_map do |pair|
              next unless (key = symbol_key(pair))
              next unless (value = pair.value.str_content)

              [key, value]
            end.to_h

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
      end
    end
  end
end
