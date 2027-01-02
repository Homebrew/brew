# typed: strict
# frozen_string_literal: true

require "rubocops/shared/depends_on_helper"

module RuboCop
  module Cop
    module Cask
      # Disallows checksums for an operating system that the cask's
      # `depends_on` stanzas exclude. `brew bump` and CI skip that operating
      # system, so its checksums are never used and would silently go stale.
      # This includes `:no_check`, which is just as unused.
      # There is no autocorrection because choosing between removing the checksum
      # and changing the dependency requires knowing the intended platforms.
      #
      # ### Example
      #
      # ```ruby
      # # bad
      # sha256 arm:         "...",
      #        arm64_linux: "..."
      #
      # depends_on macos: :monterey
      #
      # # good
      # sha256 arm:         "...",
      #        arm64_linux: "..."
      #
      # on_macos do
      #   depends_on macos: :monterey
      # end
      # ```
      class UnsupportedPlatformChecksum < Base
        include CaskHelp
        include DependsOnHelper

        MESSAGES = T.let({
          macos: "Linux checksum in a cask that requires macOS. Remove it or, if the cask supports Linux, " \
                 "remove `depends_on :macos` or move a versioned macOS dependency to `on_macos`.",
          linux: "macOS checksum in a cask that requires Linux. Remove it or, if the cask supports macOS, " \
                 "remove the Linux dependency.",
        }.freeze, T::Hash[Symbol, String])

        sig { override.params(cask_block: RuboCop::Cask::AST::CaskBlock).void }
        def on_cask(cask_block)
          required_os_by_arch = T.let({}, T::Hash[Symbol, Symbol])
          depends_on_calls(cask_block.cask_node).each do |node|
            # Dependencies inside OS or `language` blocks don't limit the whole cask to that OS.
            blocks = enclosing_block_methods(node)
            next if (blocks - RuboCop::Cask::Constants::ARCH_BLOCK_METHODS).any?
            next unless (os = required_os(node))

            block_arches(blocks).each { |arch| required_os_by_arch[arch] = os }
          end
          return if required_os_by_arch.empty?

          audit_platform_checksums(cask_block, required_os_by_arch)
        end

        private

        sig { params(cask_block: RuboCop::Cask::AST::CaskBlock, required_os_by_arch: T::Hash[Symbol, Symbol]).void }
        def audit_platform_checksums(cask_block, required_os_by_arch)
          sha256_calls(cask_block.cask_node).each do |node|
            argument = node.first_argument
            blocks = enclosing_block_methods(node)
            checksums = if argument.is_a?(RuboCop::AST::HashNode)
              argument.pairs.filter_map do |pair|
                next unless (key = symbol_key(pair))

                os = key.end_with?("_linux") ? :linux : :macos
                arch = key.start_with?("arm") ? :on_arm : :on_intel
                [pair, os, [arch]]
              end
            elsif blocks.include?(:on_linux)
              [[node, :linux, block_arches(blocks)]]
            elsif blocks.intersect?(RuboCop::Cask::Constants::MACOS_BLOCK_METHODS)
              [[node, :macos, block_arches(blocks)]]
            else
              []
            end

            checksums.each do |checksum_node, os, arches|
              # A checksum is only unused if every architecture it covers excludes its OS.
              cask_os, *others = required_os_by_arch.values_at(*arches).uniq
              next if cask_os.nil? || others.present? || cask_os == os

              add_offense(checksum_node, message: MESSAGES.fetch(cask_os))
            end
          end
        end

        sig { params(blocks: T::Array[Symbol]).returns(T::Array[Symbol]) }
        def block_arches(blocks)
          (blocks & RuboCop::Cask::Constants::ARCH_BLOCK_METHODS).presence ||
            RuboCop::Cask::Constants::ARCH_BLOCK_METHODS
        end

        sig { params(node: RuboCop::AST::SendNode).returns(T::Array[Symbol]) }
        def enclosing_block_methods(node)
          node.each_ancestor(:any_block)
              .take_while { |ancestor| !ancestor.cask_block? }
              .grep(RuboCop::AST::BlockNode)
              .map(&:method_name)
        end

        def_node_search :depends_on_calls, "(send nil? :depends_on ...)"
        def_node_search :sha256_calls, "(send nil? :sha256 _ ...)"
      end
    end
  end
end
