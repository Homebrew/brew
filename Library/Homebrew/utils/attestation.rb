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
      # A bottle of a tap whose bottles cannot have attestations installs unverified.
      nil
    rescue Homebrew::Attestation::VerificationUnavailableError => e
      raise CannotInstallFormulaError, <<~EOS
        Homebrew cannot verify the build provenance attestation for #{bottle.name}.

        #{e}
      EOS
    rescue Homebrew::Attestation::MissingAttestationError, Homebrew::Attestation::InvalidAttestationError => e
      attestation = if e.is_a?(Homebrew::Attestation::MissingAttestationError)
        return unless Homebrew::Attestation.required?(Utils::Bottles.tag, bottle)

        "no"
      else
        "an invalid"
      end
      tap = Homebrew::Attestation.bottle_tap(bottle)
      issues_url = tap&.issues_url || tap&.remote
      raise CannotInstallFormulaError, <<~EOS
        The bottle for #{bottle.name} has #{attestation} build provenance attestation.

        This may indicate that the bottle was not produced by the expected
        tap, or was maliciously inserted into the expected tap's bottle
        storage.

        Additional context:

        #{e}

        An outdated Homebrew cannot verify every new bottle, so run `brew update`
        and try again. If the bottle is still rejected, please report it:
          #{issues_url}

        To skip attestation verification, set `HOMEBREW_NO_VERIFY_ATTESTATIONS=1`.
      EOS
    end
  end
end
