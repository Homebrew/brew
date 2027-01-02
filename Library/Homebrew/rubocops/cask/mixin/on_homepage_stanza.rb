# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    module Cask
      # Common functionality for checking homepage stanzas.
      # @requires_ancestor: RuboCop::Cop::Cask::HomepageUrlStyling
      module OnHomepageStanza
        extend Forwardable
        include CaskHelp

        sig { override.params(cask_block: T.nilable(RuboCop::Cask::AST::CaskBlock)).void }
        def on_cask(cask_block)
          @cask_block = T.let(cask_block, T.nilable(RuboCop::Cask::AST::CaskBlock))

          toplevel_stanzas.select(&:homepage?).each do |stanza|
            on_homepage_stanza(stanza)
          end
        end

        private

        sig { returns(T.nilable(RuboCop::Cask::AST::CaskBlock)) }
        attr_reader :cask_block

        delegate toplevel_stanzas: :cask_block
      end
    end
  end
end
