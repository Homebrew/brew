# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    module Homebrew
      class OSDependsOn
        private

        sig { params(node: RuboCop::AST::BlockNode, os: Symbol).void }
        def add_missing_os_dependency(node, os)
          body = node.body
          return unless body

          top_level_stanzas = direct_stanzas(body)
          stanzas = top_level_stanzas.flat_map { |stanza| [stanza, *platform_block_stanzas(stanza)] }
          os_depends_on = body.each_node(:send).any? do |send_node|
            send_node = T.cast(send_node, RuboCop::AST::SendNode)
            next false unless send_node.method?(:depends_on)

            required_os(send_node)
          end
          return if os_depends_on

          os_stanza = stanzas.find { |stanza| os_only_stanza?(stanza, os) }
          return unless os_stanza

          macos = os == :macos
          os_name = macos ? "macOS" : "Linux"
          other_os = macos ? :linux : :macos
          other_os_block = macos ? :on_linux : :on_macos
          # `on_system` always spans both operating systems, so it can never imply a bare OS dependency.
          if stanzas.any? { |stanza| stanza.method?(:on_system) || stanza.method?(other_os_block) } ||
             stanzas.any? { |stanza| os_only_stanza?(stanza, other_os) }
            add_offense(
              os_stanza,
              message: "Move this #{os_name}-only stanza into an `on_#{os}` block for cross-platform casks.",
            )
            return
          end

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
            else
              corrector.insert_before(
                range_by_whole_lines(os_stanza.source_range, include_final_newline: false),
                "  depends_on :#{os}\n\n",
              )
            end
          end
        end
      end
    end
  end
end
