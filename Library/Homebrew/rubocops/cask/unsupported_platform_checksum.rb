# typed: strict
# frozen_string_literal: true

require "rubocops/shared/depends_on_helper"

module RuboCop
  module Cop
    module Cask
      # This cop disallows checksums for an operating system that the cask's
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

          sha256_calls(cask_block.cask_node).each do |node|
            argument = node.first_argument
            blocks = enclosing_block_methods(node)
            checksums = if argument.hash_type?
              argument.pairs.filter_map do |pair|
                next unless (key = symbol_key(pair))

                os = if key.end_with?("_linux")
                  :linux
                else
                  :macos
                end
                arch = if key.start_with?("arm")
                  :on_arm
                else
                  :on_intel
                end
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
              cask_os, *others = arches.map { |arch| required_os_by_arch[arch] }.uniq
              next if cask_os.nil? || others.present? || cask_os == os

              add_offense(checksum_node, message: MESSAGES.fetch(cask_os))
            end
          end
        end

        private

        sig { params(blocks: T::Array[Symbol]).returns(T::Array[Symbol]) }
        def block_arches(blocks)
          (blocks & RuboCop::Cask::Constants::ARCH_BLOCK_METHODS).presence ||
            RuboCop::Cask::Constants::ARCH_BLOCK_METHODS
        end

        sig { params(node: RuboCop::AST::SendNode).returns(T::Array[Symbol]) }
        def enclosing_block_methods(node)
          node.each_ancestor(:any_block).take_while { |ancestor| !ancestor.cask_block? }.map(&:method_name)
        end

        def_node_search :depends_on_calls, "(send nil? :depends_on ...)"
        def_node_search :sha256_calls, "(send nil? :sha256 _ ...)"
      end
    end
  end
end
