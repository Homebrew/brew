# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    module Cask
      class NoOverrides < Base
        include CaskHelp

        # These stanzas can be overridden by `on_*` blocks, so take them into account.
        # TODO: Update this list when stanzas in `Cask::DSL` start or stop calling `set_unique_stanza`.
        OVERRIDABLE_METHODS = [
          :appcast, :arch, :auto_updates, :container,
          :desc, :homepage, :os, :sha256, :url, :version
        ].freeze

        sig { override.params(cask_block: RuboCop::Cask::AST::CaskBlock).void }
        def on_cask(cask_block)
          message = "Do not use a top-level `%<stanza>s` stanza as the default. " \
                    "Add it to an `on_{system}` block instead. " \
                    "Use `:or_older` or `:or_newer` to specify a range of macOS versions."
          cask_stanzas = cask_block.toplevel_stanzas

          return if (on_blocks = on_system_methods(cask_stanzas)).none?

          stanzas_in_blocks = on_system_stanzas(on_blocks)

          cask_stanzas.each do |stanza|
            # Skip if the stanza is not allowed to be overridden.
            next unless OVERRIDABLE_METHODS.include?(stanza.stanza_name)
            # Skip if the stanza outside of a block is not also in an `on_*` block.
            next unless stanzas_in_blocks.include?(stanza.stanza_name)

            add_offense(stanza.stanza_node, message: format(message, stanza: stanza.stanza_name))
          end
        end

        sig { params(on_system: T::Array[RuboCop::Cask::AST::Stanza]).returns(T::Set[Symbol]) }
        def on_system_stanzas(on_system)
          message = "Do not use a `depends_on macos:` stanza inside an `on_{system}` block. " \
                    "Add it once to specify the oldest macOS supported by any version in the cask."
          names = T.let(Set.new, T::Set[Symbol])
          blocks = on_system.map(&:method_node).grep(RuboCop::AST::BlockNode)

          # Check if multiple `on_{system}` blocks have different `depends_on macos:` versions.
          # If so, this indicates architecture-specific requirements and is allowed.
          allow_macos_depends_in_blocks = different_macos_versions?(blocks)

          on_system_methods = (OnSystemConditionalsHelper::ON_SYSTEM_OPTIONS - [:macos]).map { |m| :"on_#{m}" }
          blocks.each do |node|
            node.each_descendant(:send).grep(RuboCop::AST::SendNode).each do |send_node|
              # Skip (nested) `livecheck` block as its `url` is different
              # from a download `url`.
              next if send_node.method?(:livecheck) || inside_livecheck_defined?(send_node)
              # Skip string interpolations.
              if send_node.ancestors.drop_while { |a| !a.begin_type? }.any? { |a| a.type?(:dstr, :regexp) }
                next
              end
              next if RuboCop::Cask::Constants::ON_SYSTEM_METHODS.include?(send_node.method_name)

              macos_pair = macos_dependency_pair(send_node)
              # `depends_on macos: :any` declares no minimum version to hoist.
              if macos_pair && macos_pair.value != s(:sym, :any) &&
                 on_system_methods.include?(node.method_name) &&
                 !allow_macos_depends_in_blocks
                # Allow `depends_on macos:` in multiple `on_{system}` blocks for architecture-specific requirements
                add_offense(send_node, message:)
              end

              names.add(send_node.method_name)
            end
          end
          names
        end

        sig { params(blocks: T::Array[RuboCop::AST::BlockNode]).returns(T::Boolean) }
        def different_macos_versions?(blocks)
          macos_versions = T.let(Set.new, T::Set[String])
          blocks.each do |node|
            node.each_descendant(:send).grep(RuboCop::AST::SendNode).each do |send_node|
              next if send_node.receiver || !send_node.method?(:depends_on)

              if (macos_pair = macos_dependency_pair(send_node))
                macos_versions << macos_pair.value.source.to_s
              elsif send_node.first_argument == s(:sym, :macos)
                macos_versions << ":any"
              end
            end
          end
          macos_versions.size > 1
        end

        sig { params(send_node: RuboCop::AST::SendNode).returns(T.nilable(RuboCop::AST::PairNode)) }
        def macos_dependency_pair(send_node)
          return unless send_node.method?(:depends_on)
          return unless (hash = send_node.first_argument).is_a?(RuboCop::AST::HashNode)

          hash.pairs.find { |pair| pair.key == s(:sym, :macos) }
        end

        sig { params(node: RuboCop::AST::Node).returns(T::Boolean) }
        def inside_livecheck_defined?(node)
          single_stanza_livecheck_defined?(node) || multi_stanza_livecheck_defined?(node)
        end

        sig { params(node: RuboCop::AST::Node).returns(T::Boolean) }
        def single_stanza_livecheck_defined?(node)
          parent = node.parent
          parent.is_a?(RuboCop::AST::BlockNode) && parent.method?(:livecheck)
        end

        sig { params(node: RuboCop::AST::Node).returns(T::Boolean) }
        def multi_stanza_livecheck_defined?(node)
          parent = node.parent
          !!(parent&.begin_type? && single_stanza_livecheck_defined?(parent))
        end
      end
    end
  end
end
