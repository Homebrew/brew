# typed: strict
# frozen_string_literal: true

require "rubocops/shared/install_steps_helper"

module RuboCop
  module Cop
    module Cask
      # Checks declarative install step usage.
      class InstallSteps < Base
        extend AutoCorrector
        include CaskHelp
        include ::RuboCop::Cop::InstallStepsHelper

        INSTALL_STEP_PAIRS = T.let(
          {
            preflight:            :preflight_steps,
            postflight:           :postflight_steps,
            uninstall_preflight:  :uninstall_preflight_steps,
            uninstall_postflight: :uninstall_postflight_steps,
          }.freeze,
          T::Hash[Symbol, Symbol],
        )
        LEGACY_FLIGHT_MSG = "Casks must use `%<steps>s` instead of `%<flight>s`."
        KEYCHAIN_HASHES_SOURCE =
          'hashes = stdout.lines.grep(/^SHA-256 hash:/) { |l| l.split(":").second.strip }'
        keychain_delete_source = <<~RUBY.gsub(/\s+/, " ").strip
          hashes.each do |h|
            system_command "/usr/bin/security",
                           args: ["delete-certificate", "-Z", h],
                           sudo: true
          end
        RUBY
        KEYCHAIN_DELETE_SOURCE = T.let(keychain_delete_source.freeze, String)
        CERTIFICATE_EXISTS_GUARD_SOURCE = "next unless cert.exist?"
        certificate_fingerprint_source = <<~RUBY.gsub(/\s+/, " ").strip
          stdout, * = system_command "/usr/bin/openssl",
                                     args: ["x509", "-fingerprint", "-sha256", "-noout", "-in", cert]
        RUBY
        CERTIFICATE_FINGERPRINT_SOURCE = T.let(certificate_fingerprint_source.freeze, String)
        CERTIFICATE_HASH_SOURCE = 'hash = stdout.lines.first.split("=").second.delete(":").strip'
        certificate_hash_delete_source = <<~RUBY.gsub(/\s+/, " ").strip
          if hashes.include?(hash)
            system_command "/usr/bin/security",
                           args: ["delete-certificate", "-Z", hash],
                           sudo: true
          end
        RUBY
        CERTIFICATE_HASH_DELETE_SOURCE = T.let(certificate_hash_delete_source.freeze, String)

        sig { override.params(cask_block: RuboCop::Cask::AST::CaskBlock).void }
        def on_cask(cask_block)
          stanzas = cask_block.stanzas
          INSTALL_STEP_PAIRS.each do |flight_block, steps_block|
            next unless (flight_stanza = stanzas.find { |stanza| stanza.stanza_name == flight_block })

            steps_stanza = stanzas.find { |stanza| stanza.stanza_name == steps_block }
            converted_flight = autocorrect_flight_block?(flight_stanza, steps_block) if steps_stanza.nil?

            next if converted_flight

            add_offense(flight_stanza.method_node,
                        message: format(LEGACY_FLIGHT_MSG, steps: steps_block, flight: flight_block))
          end

          stanzas.each do |stanza|
            next unless INSTALL_STEP_PAIRS.value?(stanza.stanza_name)
            next unless stanza.method_node.block_type?

            block_node = T.cast(stanza.method_node, RuboCop::AST::BlockNode)
            add_compatibility_step_offenses(block_node, allowed_methods: CASK_ALLOWED_STEP_METHODS)
            if (offense_node = brew_ruby_step_node(block_node))
              add_offense(offense_node, message: BREW_RUBY_STEP_MSG)
              next
            end
            next unless (offense_node = install_step_block_offense_node(
              block_node,
              allowed_methods: CASK_ALLOWED_STEP_METHODS,
            ))

            add_offense(offense_node, message: step_block_msg(CASK_ALLOWED_STEP_METHODS))
          end
        end

        private

        sig { params(flight_stanza: RuboCop::Cask::AST::Stanza, steps_block: Symbol).returns(T::Boolean) }
        def autocorrect_flight_block?(flight_stanza, steps_block)
          return false unless flight_stanza.method_node.block_type?

          block_node = T.cast(flight_stanza.method_node, RuboCop::AST::BlockNode)
          step_lines = keychain_certificate_step_lines(block_node.body) ||
                       simple_install_step_lines(block_node.body,
                                                 default_base:        :staged_path,
                                                 default_source_base: :staged_path,
                                                 default_target_base: :staged_path,
                                                 rebuild_actions:     false,
                                                 permission_actions:  true)
          return false if step_lines.blank?

          add_offense(block_node,
                      message: format(SIMPLE_STEP_CONVERSION_MSG, steps_block:)) do |corrector|
            corrector.replace(
              block_node,
              install_steps_block_source(steps_block, step_lines, block_node.source_range.column),
            )
          end
          true
        end
      end

      require_relative "install_steps/keychain"
    end
  end
end
