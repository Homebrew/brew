# typed: strict
# frozen_string_literal: true

require "forwardable"
require "rubocops/shared/on_system_conditionals_helper"

module RuboCop
  module Cop
    module Cask
      # Makes sure that OS conditionals are consistent.
      #
      # ### Example
      #
      # ```ruby
      # # bad
      # cask 'foo' do
      #   if MacOS.version == :tahoe
      #     sha256 "..."
      #   end
      # end
      #
      # # good
      # cask 'foo' do
      #   on_tahoe do
      #     sha256 "..."
      #   end
      # end
      # ```
      class OnSystemConditionals < Base
        extend Forwardable
        extend AutoCorrector
        include OnSystemConditionalsHelper
        include CaskHelp

        FLIGHT_STANZA_NAMES = [:preflight, :postflight, :uninstall_preflight, :uninstall_postflight].freeze
        ON_SYSTEM_BLOCK_METHODS = T.let(
          [*RuboCop::Cask::Constants::ON_SYSTEM_METHODS, :on_system].freeze,
          T::Array[Symbol],
        )
        SHA256_KEYS = T.let(
          {
            macos: { arm64: :arm, intel: :intel, x86_64: :intel },
            linux: { arm64: :arm64_linux, intel: :x86_64_linux, x86_64: :x86_64_linux },
          }.freeze,
          T::Hash[Symbol, T::Hash[Symbol, Symbol]],
        )
        OS_SHA256_MESSAGE = "Don't nest `sha256` stanzas in `on_macos` and `on_linux` blocks"

        private

        sig { returns(T::Array[Symbol]) }
        def linux_arches
          # A scalar also covers omitted Linux architectures, unless dependencies exclude them.
          linux_arches = linux_architectures
          return [:arm64, :intel] if linux_arches.empty? || (linux_arches - [:arm64, :intel, :x86_64]).any?

          linux_arches
        end

        sig { returns(T::Array[Symbol]) }
        def linux_architectures
          cask_body&.each_node(:send).to_a.grep(RuboCop::AST::SendNode).filter_map do |node|
            next if !node.method?(:depends_on) || !node.receiver.nil?
            next unless (argument = node.first_argument).is_a?(RuboCop::AST::HashNode)

            arch_pair = argument.pairs.find { |pair| pair.key == s(:sym, :arch) }
            next unless arch_pair

            scope = node.each_ancestor(:block).take_while { |block| !block.cask_block? }.grep(RuboCop::AST::BlockNode)
            next if scope.any? { |block| block.method?(:on_macos) }
            next :unknown unless scope.all? { |block| block.method?(:on_linux) }

            arch = arch_pair.value
            arch.is_a?(RuboCop::AST::SymbolNode) ? arch.value : :unknown
          end
        end

        sig { returns(T.nilable(RuboCop::Cask::AST::CaskBlock)) }
        attr_reader :cask_block

        delegate [:toplevel_stanzas, :cask_body] => :cask_block

        sig { params(node: RuboCop::AST::Node).returns(T::Boolean) }
        def cask_on_system_conditional_block?(node)
          method_node = node.method_node
          return false unless method_node
          return false unless method_node.receiver.nil?
          return false unless ON_SYSTEM_BLOCK_METHODS.include?(method_node.method_name)

          node.each_ancestor.any?(&:cask_block?)
        end

        def_node_search :sha256_on_arch_stanzas, <<~PATTERN
          $(block
            (send nil? ${:on_intel :on_arm})
            (args)
            (send nil? :sha256
              (str $_)))
        PATTERN

        def_node_search :version_and_sha256_on_arch_stanzas, <<~PATTERN
          $(block
            (send nil? ${:on_intel :on_arm})
            (args)
            (begin
              (send nil? :version (str $_))
              (send nil? :sha256 (str $_))))
        PATTERN
      end

      require_relative "on_system_conditionals/callbacks"
      require_relative "on_system_conditionals/checksums"
      require_relative "on_system_conditionals/stanzas"
    end
  end
end
