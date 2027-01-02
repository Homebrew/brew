# typed: strict
# frozen_string_literal: true

require "rubocops/shared/url_helper"

module RuboCop
  module Cop
    module Cask
      # Checks that a cask's `url` stanza is formatted correctly.
      #
      class Url < Base
        extend AutoCorrector
        include OnUrlStanza
        include UrlHelper

        sig { params(stanza: RuboCop::Cask::AST::Stanza).void }
        def on_url_stanza(stanza)
          if stanza.stanza_node.block_type?
            if cask_tap == "homebrew-cask"
              add_offense(stanza.stanza_node, message: 'Do not use `url "..." do` blocks in Homebrew/homebrew-cask.')
            end
            return
          end

          stanza_node = T.cast(stanza.stanza_node, RuboCop::AST::SendNode)
          url_stanza = stanza_node.first_argument
          hash_node = stanza_node.last_argument

          if url_stanza.nil? || url_stanza.hash_type?
            add_offense(stanza_node, message: "The `url` stanza requires a URL argument.")
            return
          end

          audit_url(:cask, [stanza_node], [])
          audit_archive_urls([stanza_node])

          audit_url_protocol(stanza_node, url_stanza)

          return unless hash_node.is_a?(RuboCop::AST::HashNode)

          hash_node.each_child_node.each_cons(2) do |parameters|
            previous_parameter = parameters.fetch(0)
            parameter = parameters.fetch(1)
            next if parameter.first_line > previous_parameter.last_line

            add_offense(
              parameter,
              message: "Keyword URL parameter should be on a new indented line.",
            ) do |corrector|
              indentation = " " * url_stanza.loc.column
              corrector.replace(
                range_between(previous_parameter.source_range&.end_pos, parameter.source_range&.begin_pos),
                ",\n#{indentation}",
              )
            end
          end

          return if hash_node.first_line > url_stanza.last_line && hash_node.loc.column > stanza_node.loc.column

          add_offense(
            stanza_node,
            message: "Keyword URL parameter should be on a new indented line.",
          ) do |corrector|
            indentation = " " * url_stanza.loc.column
            corrector.replace(
              range_between(end_column(url_stanza), start_column(hash_node)),
              ",\n#{indentation}",
            )
          end
        end

        private

        sig { params(stanza_node: RuboCop::AST::SendNode, url_stanza: RuboCop::AST::Node).void }
        def audit_url_protocol(stanza_node, url_stanza)
          if cask_tap == "homebrew-cask" && !url_stanza.type?(:str, :dstr)
            add_offense(url_stanza, message: "Casks in homebrew/cask should use string literal URLs.")
          end

          # Check for http:// URLs in homebrew-cask (skip deprecated/disabled casks)
          # TODO: Remove the deprecated/disabled check after Homebrew/cask has no more
          # deprecated/disabled casks using http:// URLs
          deprecated_or_disabled = toplevel_stanzas.any? { |s| [:deprecate!, :disable!].include?(s.stanza_name) }
          if cask_tap == "homebrew-cask" && !deprecated_or_disabled && url_stanza.source&.match?(%r{^"http://})
            add_offense(
              stanza_node,
              message: "Casks in homebrew/cask should not use http:// URLs",
            ) do |corrector|
              corrector.replace(stanza_node, stanza_node.source.to_s.sub("http://", "https://"))
            end
          end
        end
      end
    end
  end
end
