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
      begin
        Homebrew::Attestation.check_formula_attestation bottle
      rescue Homebrew::Attestation::GhIncompatible
        # A small but significant number of users have developer mode enabled
        # but *also* haven't upgraded in a long time, meaning that their `gh`
        # version is too old to perform attestations.
        raise CannotInstallFormulaError, <<~EOS
          The bottle for #{bottle.name} could not be verified.

          This typically indicates an outdated or incompatible `gh` CLI.

          Please confirm that you're running the latest version of `gh`
          by performing an upgrade before retrying:

            brew update
            brew upgrade gh
        EOS
      rescue Homebrew::Attestation::GhAuthInvalid
        # Only raise an error if we explicitly opted-in to verification.
        raise CannotInstallFormulaError, <<~EOS if Homebrew::EnvConfig.verify_attestations?
          The bottle for #{bottle.name} could not be verified.

          This typically indicates an invalid GitHub API token.

          If you have `$HOMEBREW_GITHUB_API_TOKEN` set, check it is correct
          or unset it and instead run:

            gh auth login
        EOS

        # If we didn't explicitly opt-in, then quietly opt-out in the case of invalid credentials.
        # Based on user reports, a significant number of users are running with stale tokens.
        ENV["HOMEBREW_NO_VERIFY_ATTESTATIONS"] = "1"
      rescue Homebrew::Attestation::GhAuthNeeded
        raise CannotInstallFormulaError, <<~EOS
          The bottle for #{bottle.name} could not be verified.

          This typically indicates a missing GitHub API token, which you
          can resolve either by setting `$HOMEBREW_GITHUB_API_TOKEN` or
          by running:

            gh auth login
        EOS
      rescue Homebrew::Attestation::RateLimitExceededError
        raise CannotInstallFormulaError, <<~EOS
          The bottle for #{bottle.name} could not be verified.

          Attestation verification could not complete because the GitHub API rate
          limit was exceeded. Please try again later.
        EOS
      rescue Homebrew::Attestation::UnsupportedTapError
        # A tap bottle that cannot be verified installs like one that has no attestation.
        nil
      rescue Homebrew::Attestation::MissingAttestationError, Homebrew::Attestation::InvalidAttestationError => e
        if e.is_a?(Homebrew::Attestation::MissingAttestationError)
          # Only a Homebrew/core bottle can need an attestation: a third-party tap may not attest its bottles.
          owner = bottle.resource.owner
          return if !owner.is_a?(Formula) || !owner.tap&.core_tap? ||
                    !Homebrew::Attestation.required?(Utils::Bottles.tag, bottle.name)
        end

        raise CannotInstallFormulaError, <<~EOS
          The bottle for #{bottle.name} has an invalid build provenance attestation.

          This may indicate that the bottle was not produced by the expected
          tap, or was maliciously inserted into the expected tap's bottle
          storage.

          Additional context:

          #{e}
        EOS
      end
    rescue CannotInstallFormulaError => e
      raise CannotInstallFormulaError, <<~EOS
        #{e.message.chomp}

        To skip attestation verification, set `HOMEBREW_NO_VERIFY_ATTESTATIONS=1`.
      EOS
    end
  end
end
