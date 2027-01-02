# typed: strict
# frozen_string_literal: true

require "macos_version"
require "rubocops/cask/constants/stanza"
require "rubocops/shared/depends_on_helper"

module RuboCop
  module Cop
    module Homebrew
      class OSDependsOn < Base
        extend AutoCorrector
        include RangeHelp
        include DependsOnHelper

        MACOS_ONLY_CASK_STANZAS = [
          :app,
          :audio_unit_plugin,
          :colorpicker,
          :dictionary,
          :input_method,
          :internet_plugin,
          :keyboard_layout,
          :mdimporter,
          :pkg,
          :prefpane,
          :qlplugin,
          :screen_saver,
          :service,
          :suite,
          :vst_plugin,
          :vst3_plugin,
        ].freeze
        LINUX_ONLY_CASK_STANZAS = [:app_image].freeze
        PLATFORM_BLOCKS = [:on_arm, :on_intel, :on_system].freeze

        CASK_STANZA_ORDER = T.let(RuboCop::Cask::Constants::STANZA_ORDER, T::Array[Symbol])
        MACOS_DEPENDENCY_STANZAS = [:macos, :maximum_macos].freeze

        RESTRICT_ON_SEND = [:depends_on].freeze

        sig { params(node: RuboCop::AST::BlockNode).void }
        def on_block(node)
          send_node = node.children.first
          return unless send_node.is_a?(RuboCop::AST::SendNode)
          return unless send_node.method?(:cask)

          add_missing_os_dependency(node, :macos)
          add_missing_os_dependency(node, :linux)
        end
        alias on_numblock on_block
        alias on_itblock on_block

        # `depends_on` has no receiver, so it is never a `csend` node.
        # rubocop:disable InternalAffairs/OnSendWithoutOnCSend
        sig { params(node: RuboCop::AST::SendNode).void }
        def on_send(node)
          depends_on_pairs(node).each do |pair|
            key = symbol_key(pair)
            next unless MACOS_DEPENDENCY_STANZAS.include?(key)

            match = pair.value.str_content&.match(/\A\s*(?<comparator>>=|<=)\s*:(?<version>\S+)\s*\z/)
            next unless match

            replacement_key = if match[:comparator] == "<="
              :maximum_macos
            else
              :macos
            end
            message = "Use `depends_on #{replacement_key}: :#{match[:version]}`."
            add_offense(pair.value, message:) do |corrector|
              corrector.replace(pair, "#{replacement_key}: :#{match[:version]}")
            end
          end

          check_redundant_bare_macos(node)
          check_conflicting_os_requirements(node)

          macos_pairs = depends_on_pairs(node).select { |pair| symbol_key(pair) == :macos }
          return if node.receiver || macos_pairs.empty?

          oldest_macos = MacOSVersion::SYMBOLS.values.map { |release| MacOSVersion.new(release) }.min
          return unless oldest_macos

          check_macos_block(node, macos_pairs, oldest_macos)
        end
        # rubocop:enable InternalAffairs/OnSendWithoutOnCSend

        private

        sig {
          params(node: RuboCop::AST::SendNode, macos_pairs: T::Array[RuboCop::AST::PairNode],
                 oldest_macos: MacOSVersion)
            .void
        }
        def check_macos_block(node, macos_pairs, oldest_macos)
          os_block = node.each_ancestor(:any_block).grep(RuboCop::AST::BlockNode).any? do |ancestor|
            RuboCop::Cask::Constants::OS_BLOCK_METHODS.include?(ancestor.method_name)
          end
          sibling_macos = sibling_depends_on_calls(node).any? { |sibling| bare_os_depends_on?(sibling, :macos) }
          comments = processed_source.comments.any? do |comment|
            comment.source_range.line.between?(node.first_line, node.last_line)
          end
          can_replace = !os_block && !sibling_macos && !comments
          macos_pairs.each do |pair|
            next unless redundant_macos_version?(node, pair.value, oldest_macos)

            hash = pair.parent
            next unless hash.is_a?(RuboCop::AST::HashNode)

            tagged_formula = pair.value.array_type? && !pair.value.child_nodes.one?
            message = redundant_macos_message(os_block:, only_pair: hash.pairs.one?)
            add_offense(pair, message:) do |corrector|
              next if !can_replace || tagged_formula
              next if !hash.pairs.one? || !node.arguments.one?

              corrector.replace(hash, ":macos")
            end
          end
        end

        sig { params(os_block: T::Boolean, only_pair: T::Boolean).returns(String) }
        def redundant_macos_message(os_block:, only_pair:)
          if os_block
            "Remove the redundant minimum macOS dependency from this OS block."
          elsif !only_pair
            "Remove the redundant `macos:` pair and add a separate `depends_on :macos`."
          else
            "Use `depends_on :macos` instead of a redundant minimum macOS version."
          end
        end

        sig {
          params(node: RuboCop::AST::SendNode, value: RuboCop::AST::Node, oldest_macos: MacOSVersion)
            .returns(T::Boolean)
        }
        def redundant_macos_version?(node, value, oldest_macos)
          if value.array_type? && (value.child_nodes.one? || node.each_ancestor(:class).any?)
            value = value.child_nodes.first
          end
          return false unless value.is_a?(RuboCop::AST::SymbolNode)

          version = MacOSVersion::RELEASES[value.value]
          return false unless version

          MacOSVersion.new(version) <= oldest_macos
        end

        sig { params(node: RuboCop::AST::SendNode).void }
        def check_redundant_bare_macos(node)
          return unless bare_os_depends_on?(node, :macos)
          return unless sibling_depends_on_calls(node).flat_map { |sibling| depends_on_pairs(sibling) }.any? do |pair|
            MACOS_DEPENDENCY_STANZAS.include?(symbol_key(pair))
          end

          message = "Remove redundant `depends_on :macos`."
          add_offense(node, message:) do |corrector|
            next if processed_source.comments.any? do |comment|
              comment.source_range.line.between?(node.first_line, node.last_line)
            end

            corrector.remove(range_by_whole_lines(node.source_range, include_final_newline: true))
          end
        end

        sig { params(node: RuboCop::AST::SendNode).void }
        def check_conflicting_os_requirements(node)
          return if !bare_os_depends_on?(node, :linux) &&
                    depends_on_pairs(node).none? { |pair| MACOS_DEPENDENCY_STANZAS.include?(symbol_key(pair)) }
          return unless sibling_depends_on_calls(node).any? do |sibling|
            next false if sibling == node

            if bare_os_depends_on?(node, :linux)
              required_os(sibling) == :macos
            else
              bare_os_depends_on?(sibling, :linux)
            end
          end

          add_offense(node, message: "`depends_on` cannot be macOS-only and Linux-only.")
        end

        sig { params(node: RuboCop::AST::BlockNode, os: Symbol).void }
        def add_missing_os_dependency(node, os)
          body = node.body
          return unless body

          top_level_stanzas = direct_stanzas(body)
          stanzas = top_level_stanzas.flat_map { |stanza| [stanza, *platform_block_stanzas(stanza)] }
          return if body.each_node(:send).any? do |send_node|
            send_node.is_a?(RuboCop::AST::SendNode) && send_node.method?(:depends_on) && required_os(send_node)
          end

          os_stanza = stanzas.find { |stanza| os_only_stanza?(stanza, os) }
          return unless os_stanza

          os_name, other_os, other_os_block = if os == :macos
            ["macOS", :linux, :on_linux]
          else
            ["Linux", :macos, :on_macos]
          end
          # `on_system` always spans both operating systems, so it can never imply a bare OS dependency.
          if stanzas.any? do |stanza|
               [:on_system, other_os_block].include?(stanza.method_name) || os_only_stanza?(stanza, other_os)
             end
            add_offense(
              os_stanza,
              message: "Move this #{os_name}-only stanza into an `on_#{os}` block for cross-platform casks.",
            )
            return
          end

          insert_os_dependency(os, top_level_stanzas, os_stanza, os_name)
        end

        sig { params(stanza: RuboCop::AST::SendNode, os: Symbol).returns(T::Boolean) }
        def os_only_stanza?(stanza, os)
          if os == :macos
            return MACOS_ONLY_CASK_STANZAS.include?(stanza.method_name) unless stanza.method?(:installer)

            stanza.arguments.any? do |argument|
              argument.is_a?(RuboCop::AST::HashNode) && argument.pairs.any? { |pair| symbol_key(pair) == :manual }
            end
          else
            LINUX_ONLY_CASK_STANZAS.include?(stanza.method_name)
          end
        end

        sig { params(node: RuboCop::AST::Node).returns(T::Array[RuboCop::AST::SendNode]) }
        def direct_stanzas(node)
          body_children(node).select { |child| child.type?(:send, :any_block) }
                             .map { |child| child.is_a?(RuboCop::AST::BlockNode) ? child.send_node : child }
                             .grep(RuboCop::AST::SendNode)
        end

        sig { params(stanza: RuboCop::AST::SendNode).returns(T::Array[RuboCop::AST::SendNode]) }
        def platform_block_stanzas(stanza)
          return [] unless PLATFORM_BLOCKS.include?(stanza.method_name)

          block = stanza.parent
          return [] unless block.is_a?(RuboCop::AST::BlockNode)
          return [] unless (body = block.body)

          nested_stanzas = direct_stanzas(body)
          nested_stanzas + nested_stanzas.flat_map { |nested| platform_block_stanzas(nested) }
        end

        sig { params(stanza: RuboCop::AST::SendNode).returns(Parser::Source::Range) }
        def full_stanza_source_range(stanza)
          parent = stanza.parent
          return node_range(parent) if parent.is_a?(RuboCop::AST::BlockNode) && parent.send_node == stanza

          node_range(stanza)
        end

        sig { params(node: RuboCop::AST::SendNode).returns(T::Array[RuboCop::AST::SendNode]) }
        def sibling_depends_on_calls(node)
          parent = node.parent
          siblings = parent&.begin_type? ? parent.child_nodes : [node]
          siblings.grep(RuboCop::AST::SendNode).select { |sibling| sibling.send_type? && sibling.method?(:depends_on) }
        end

        sig { params(node: RuboCop::AST::SendNode, os: Symbol).returns(T::Boolean) }
        def bare_os_depends_on?(node, os)
          node_equals?(node.first_argument, os)
        end

        sig {
          params(os: Symbol, top_level_stanzas: T::Array[RuboCop::AST::SendNode],
                 os_stanza: RuboCop::AST::SendNode, os_name: String)
            .void
        }
        def insert_os_dependency(os, top_level_stanzas, os_stanza, os_name)
          add_offense(os_stanza,
                      message: "Add `depends_on :#{os}` for #{os_name}-only casks.") do |corrector|
            depends_on_stanza_index = CASK_STANZA_ORDER.index(:depends_on) ||
                                      raise("unexpected nil value for depends_on stanza index")
            following_stanza = top_level_stanzas.find do |stanza|
              stanza_index = CASK_STANZA_ORDER.index(stanza.method_name)
              stanza_index && stanza_index > depends_on_stanza_index
            end

            if following_stanza
              corrector.insert_before(
                range_by_whole_lines(following_stanza.source_range, include_final_newline: false),
                "  depends_on :#{os}\n\n",
              )
            elsif (preceding_stanza = top_level_stanzas.rfind do |stanza|
              stanza_index = CASK_STANZA_ORDER.index(stanza.method_name)
              stanza_index && stanza_index <= depends_on_stanza_index
            end)
              corrector.insert_after(
                range_by_whole_lines(full_stanza_source_range(preceding_stanza), include_final_newline: true),
                "\n  depends_on :#{os}\n",
              )
            end
          end
        end
      end
    end
  end
end
