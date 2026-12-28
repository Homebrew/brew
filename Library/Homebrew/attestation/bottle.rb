# typed: strict
# frozen_string_literal: true

module Homebrew
  module Attestation
    # Whether the tap of `bottle` publishes an attestation with every bottle. A
    # third-party tap need not: it does if its `attestations.json` says so.
    #
    # @api private
    sig { params(bottle: Bottle).returns(T::Boolean) }
    def self.attesting_tap?(bottle)
      return false unless (tap = bottle_tap(bottle))

      tap.core_tap? || tap.attestations_required?
    end

    # Whether `bottle` for, or poured on, the system of `tag` must have an
    # attestation. Homebrew no longer builds bottles for Intel macOS or for macOS
    # versions it does not support, so there a Homebrew/core bottle that was
    # published without an attestation cannot be replaced by one that has one.
    # `portable-ruby` is the exception: its bottles are still built for them.
    #
    # @api private
    sig { params(tag: Utils::Bottles::Tag, bottle: Bottle).returns(T::Boolean) }
    def self.required?(tag, bottle)
      return attesting_tap?(bottle) unless bottle_tap(bottle)&.core_tap?

      bottle.name == "portable-ruby" || !tag.macos? ||
        (tag.standardized_arch == :arm64 && !tag.to_macos_version.outdated_release?)
    end

    # The tap of the formula that `bottle` is for.
    #
    # @api private
    sig { params(bottle: Bottle).returns(T.nilable(Tap)) }
    def self.bottle_tap(bottle)
      formula = bottle.resource.owner
      formula = formula.owner if formula.is_a?(SoftwareSpec)
      formula.tap if formula.is_a?(Formula)
    end

    # Verifies a bottle against the Sigstore bundle published in its own manifest on
    # GitHub Packages, which is downloaded with the bottle. It needs no token. A
    # Homebrew/core bottle is verified without a request, under Homebrew/core's trust
    # policy or the backfill's, as is one that a third-party tap's formula uses. A
    # third-party tap's own bottle is verified under the policy of the GitHub
    # repository that the tap's remote names.
    #
    # @return [Hash] the verified attestation
    # @raise [MissingAttestationError] if the bottle was published without a bundle
    # @raise [InvalidAttestationError] if the bundle does not attest the bottle
    # @raise [UnsupportedTapError] if the bottle's tap cannot publish attestations
    #
    # @api private
    sig { params(bottle: Bottle).returns(T::Hash[String, T.untyped]) }
    def self.check_formula_attestation(bottle)
      tap = bottle_tap(bottle)
      raise UnsupportedTapError, "#{bottle.name} is not from a tap." if tap.nil?

      missing_attestation = "attestation not found: none published with #{bottle.filename}"
      bundle = bottle.attestation_bundle
      # Another tap's formula can use Homebrew/core's bottles, e.g. by setting no `root_url`.
      core_bottle = [HOMEBREW_BOTTLE_DEFAULT_DOMAIN, Homebrew::EnvConfig.bottle_domain].any? do |domain|
        bottle.url.to_s.start_with?("#{domain}/")
      end
      if tap.core_tap? || core_bottle
        raise MissingAttestationError, missing_attestation if bundle.nil?

        return verify_core_bottle_bundles([bundle], bottle).last
      end

      signing_repo = tap.remote.to_s[GITHUB_REPOSITORY_REGEX, 1]
      if signing_repo.nil? || bottle.github_packages_manifest_resource.nil?
        raise MissingAttestationError, missing_attestation if attesting_tap?(bottle)

        raise UnsupportedTapError, "#{bottle.name} is from #{tap}, whose bottles cannot have attestations: " \
                                   "its remote is not a GitHub repository or they are not on GitHub Packages."
      end
      raise MissingAttestationError, missing_attestation if bundle.nil?

      digest = bottle.resource.checksum&.hexdigest
      raise InvalidAttestationError, "#{bottle.filename} has no formula checksum" if digest.nil?

      verify_bottle_bundles([bundle], digest, bottle.filename, signing_repo).last
    end
  end
end
