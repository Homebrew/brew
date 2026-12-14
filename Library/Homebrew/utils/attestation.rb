# typed: strict
# frozen_string_literal: true

require "attestation"
require "bottle"
require "utils/output"

module Utils
  module Attestation
    extend Utils::Output::Mixin

    sig { params(bottle: Bottle, quiet: T::Boolean).void }
    def self.check_attestation(bottle, quiet: false)
      ohai "Verifying attestation for #{bottle.name}" unless quiet
      Homebrew::Attestation.check_formula_attestation bottle
    rescue Homebrew::Attestation::UnsupportedTapError
      # A tap bottle that cannot be verified installs like one that has no attestation.
      nil
    rescue Homebrew::Attestation::MissingAttestationError, Homebrew::Attestation::InvalidAttestationError => e
      attestation = if e.is_a?(Homebrew::Attestation::MissingAttestationError)
        return unless Homebrew::Attestation.required?(Utils::Bottles.tag, bottle.name)

        "no"
      else
        "an invalid"
      end
      raise CannotInstallFormulaError, <<~EOS
        The bottle for #{bottle.name} has #{attestation} build provenance attestation.

        This may indicate that the bottle was not produced by the expected
        tap, or was maliciously inserted into the expected tap's bottle
        storage.

        Additional context:

        #{e}

        An outdated Homebrew cannot verify every new bottle, so run `brew update`
        and try again. If the bottle is still rejected, please report it:
          #{CoreTap.instance.issues_url}

        To skip attestation verification, set `HOMEBREW_NO_VERIFY_ATTESTATIONS=1`.
      EOS
    end
  end
end
