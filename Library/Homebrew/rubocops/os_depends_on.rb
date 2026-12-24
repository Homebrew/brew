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
            next unless pair.value.str_type?

            match = pair.value.value.match(/\A\s*(?<comparator>>=|<=)\s*:(?<version>\S+)\s*\z/)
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

          os_block = node.each_ancestor(:any_block).any? do |ancestor|
            RuboCop::Cask::Constants::OS_BLOCK_METHODS.include?(ancestor.method_name)
          end
          sibling_macos = sibling_depends_on_calls(node).any? { |sibling| bare_os_depends_on?(sibling, :macos) }
          comments = processed_source.comments.any? do |comment|
            comment.source_range.line.between?(node.first_line, node.last_line)
          end
          macos_pairs.each do |pair|
            value = pair.value
            if value.array_type? && (value.values.one? || node.each_ancestor(:class).any?)
              value = value.values.first
            end
            next unless value&.sym_type?

            version = MacOSVersion::RELEASES[value.value]
            next unless version
            next if MacOSVersion.new(version) > oldest_macos

            hash = pair.parent
            next unless hash&.hash_type?

            tagged_formula = pair.value.array_type? && !pair.value.values.one?
            message = if os_block
              "Remove the redundant minimum macOS dependency from this OS block."
            elsif !hash.pairs.one?
              "Remove the redundant `macos:` pair and add a separate `depends_on :macos`."
            else
              "Use `depends_on :macos` instead of a redundant minimum macOS version."
            end
            add_offense(pair, message:) do |corrector|
              next if os_block || tagged_formula
              next if !hash.pairs.one? || !node.arguments.one?
              next if sibling_macos || comments

              corrector.replace(hash, ":macos")
            end
          end
        end
        # rubocop:enable InternalAffairs/OnSendWithoutOnCSend
      end

      require_relative "os_depends_on/dependencies"
      require_relative "os_depends_on/correction"
    end
  end
end
