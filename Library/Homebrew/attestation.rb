# typed: strict
# frozen_string_literal: true

require "date"
require "utils/popen"
require "exceptions"
require "utils/output"

module Homebrew
  module Attestation
    extend Utils::Output::Mixin

    # @api private
    HOMEBREW_CORE_REPO = "Homebrew/homebrew-core"

    # @api private
    BACKFILL_REPO = "trailofbits/homebrew-brew-verify"

    # The GitHub repository that a tap's remote names, whose workflows sign the tap's bottles.
    #
    # @api private
    GITHUB_REPOSITORY_REGEX =
      %r{\A(?:https://github\.com/|ssh://git@github\.com/|git@github\.com:)([^/]+/[^/]+?)(?:\.git)?/*\z}

    # No backfill attestations after this date are considered valid.
    #
    # This date is shortly after the backfill operation for homebrew-core
    # completed, as can be seen here: <https://github.com/trailofbits/homebrew-brew-verify/attestations>.
    #
    # In effect, this means that, even if an attacker is able to compromise the backfill
    # signing workflow, they will be unable to convince a verifier to accept their newer,
    # malicious backfilled signatures.
    #
    # @api private
    BACKFILL_CUTOFF = DateTime.new(2024, 3, 14).freeze

    # The OIDC issuer of the certificates GitHub Actions workflows sign with.
    #
    # @api private
    GITHUB_ACTIONS_ISSUER = "https://token.actions.githubusercontent.com"

    # Raised when the attestation was not found.
    #
    # @api private
    class MissingAttestationError < RuntimeError; end

    # Raised when attestation verification fails.
    #
    # @api private
    class InvalidAttestationError < RuntimeError; end

    # Raised when bottle attestation verification is unsupported for a tap.
    #
    # @api private
    class UnsupportedTapError < RuntimeError; end

    # Whether a Homebrew/core bottle of `formula_name` for, or poured on, the system
    # of `tag` must have an attestation. Homebrew no longer builds bottles for Intel
    # macOS or for macOS versions it does not support, so there a bottle that
    # was published without an attestation cannot be replaced by one that has
    # one. `portable-ruby` is the exception: its bottles are still built for them.
    #
    # @api private
    sig { params(tag: Utils::Bottles::Tag, formula_name: String).returns(T::Boolean) }
    def self.required?(tag, formula_name)
      formula_name == "portable-ruby" || !tag.macos? ||
        (tag.standardized_arch == :arm64 && !tag.to_macos_version.outdated_release?)
    end

    # Whether a verified attestation has a subject with the bottle's SHA-256 that names the bottle.
    #
    # @api private
    sig {
      params(attestation: T::Hash[String, T.untyped], digest: String, filename: Bottle::Filename,
             signing_repo: String, subject: String).returns(T::Boolean)
    }
    def self.attests_bottle?(attestation, digest, filename, signing_repo, subject)
      # As of 2024-12-04 GitHub's Artifact Attestation feature can put multiple subjects
      # in a single attestation, so we check every subject in each attestation.
      # In particular, this happens with v2.0.0 and later of the
      # `actions/attest` action.
      attestation.dig("verificationResult", "statement", "subject").any? do |candidate|
        next false if candidate.dig("digest", "sha256") != digest

        if filename.tag == "all" && signing_repo != BACKFILL_REPO
          # :all-tagged bottles are created by `brew bottle --merge`, and are not directly
          # bound to their own filename (since they're created by deduplicating other filenames).
          # To verify these, we parse each attestation subject and look for one with a matching
          # formula (name, version), but not an exact tag match.
          # This is sound insofar as the signature has already been verified. However,
          # longer term, we should also directly attest to `:all`-tagged bottles.
          candidate["name"].match?(
            /\A#{Regexp.escape("#{filename.name}--#{filename.version}")}\.
              [^.]+\.bottle(?:\.\d+)?\.tar\.gz\z/x,
          )
        else
          candidate["name"] == subject
        end
      end
    end

    # Verifies bundles in hand for a bottle as an install does, so that nothing is
    # published that a client would reject: under the trust policy of `signing_repo`
    # and with a subject that names the bottle.
    #
    # @return [Array] the first bundle that attests the bottle and its verification result
    # @raise [InvalidAttestationError] if none does
    #
    # @api private
    sig {
      params(bundles: T::Array[String], digest: String, filename: Bottle::Filename, signing_repo: String,
             subject: T.nilable(String)).returns([String, T::Hash[String, T.untyped]])
    }
    def self.verify_bottle_bundles(bundles, digest, filename, signing_repo, subject = nil)
      subject = filename.to_s if subject.blank?
      rejections = []
      bundles.each do |bundle|
        attestation = verify_bundle(bundle, digest, signing_repo)
        return [bundle, attestation] if attests_bottle?(attestation, digest, filename, signing_repo, subject)

        rejections << "no attestation matches subject: #{subject}"
      rescue InvalidAttestationError => e
        rejections << e.message
      end
      raise InvalidAttestationError, rejections.uniq.join("\n").presence || "no attestation bundle"
    end

    # The subject of a bottle's backfilled attestation.
    #
    # @api private
    sig { params(bottle: Bottle).returns(String) }
    def self.backfill_subject(bottle)
      # Our backfilled attestation is a little unique: the subject is not just the bottle
      # filename, but also has the bottle's hosted URL hash prepended to it.
      # This was originally unintentional, but has a virtuous side effect of further
      # limiting domain separation on the backfilled signatures (by committing them to
      # their original bottle URLs).
      url_sha256 = if EnvConfig.bottle_domain_custom?
        # If our bottle is coming from a mirror, we need to recompute the expected
        # non-mirror URL to make the hash match.
        checksum = bottle.resource.checksum
        odie "#{bottle.resource.name} checksum is nil" if checksum.nil?
        path, = Utils::Bottles.path_resolved_basename HOMEBREW_BOTTLE_DEFAULT_DOMAIN, bottle.name,
                                                      checksum, bottle.filename
        url = "#{HOMEBREW_BOTTLE_DEFAULT_DOMAIN}/#{path}"

        Digest::SHA256.hexdigest(url)
      else
        Digest::SHA256.hexdigest(bottle.url.to_s)
      end
      "#{url_sha256}--#{bottle.filename}"
    end

    # Verifies bundles in hand for a homebrew-core bottle under homebrew-core's
    # trust policy or, failing that, the backfill's.
    #
    # @return [Array] the first bundle that attests the bottle and its verification result
    # @raise [InvalidAttestationError] if none does
    #
    # @api private
    sig { params(bundles: T::Array[String], bottle: Bottle).returns([String, T::Hash[String, T.untyped]]) }
    def self.verify_core_bottle_bundles(bundles, bottle)
      digest = bottle.resource.checksum&.hexdigest
      raise InvalidAttestationError, "#{bottle.filename} has no formula checksum" if digest.nil?

      begin
        verify_bottle_bundles(bundles, digest, bottle.filename, HOMEBREW_CORE_REPO)
      rescue InvalidAttestationError => e
        begin
          verify_bottle_bundles(bundles, digest, bottle.filename, BACKFILL_REPO, backfill_subject(bottle))
        rescue InvalidAttestationError => backfill_error
          raise InvalidAttestationError, [e.message, backfill_error.message].uniq.join("\n")
        end
      end
    end

    # Verifies a Sigstore bundle of build provenance for the given bottle
    # SHA-256. It makes no request: the bundle carries its transparency log
    # proof and Sigstore's trusted root is pinned in
    # `attestation/trusted_root.json`.
    #
    # The provenance must have been signed under the trust policy of
    # `signing_repo`: by one of its allow-listed workflows and refs, on a
    # GitHub-hosted runner, for the repository and owner with the expected IDs.
    # A repository with no policy of its own, i.e. a third-party tap's, only
    # has to be the one a GitHub Actions workflow signed for.
    #
    # @return [Hash] the verified statement and signing time, shaped like a
    #   `gh attestation verify --format json` result
    # @raise [InvalidAttestationError] on any verification failures
    #
    # @api private
    sig { params(bundle: String, digest: String, signing_repo: String).returns(T::Hash[String, T.untyped]) }
    def self.verify_bundle(bundle, digest, signing_repo)
      require "attestation/verifier"

      result = Verifier.verify(bundle, digest, signing_repo)
      {
        "verificationResult" => {
          "statement"          => result.statement,
          "verifiedTimestamps" => [{ "timestamp" => result.integrated_time.iso8601 }],
        },
      }
    rescue NoMatchingPatternError
      raise InvalidAttestationError.new("attestation verification failed: unsupported bundle form"), cause: nil
    rescue InvalidAttestationError
      raise
    rescue => e
      # Parser and OpenSSL messages can contain signature bytes.
      raise InvalidAttestationError.new("attestation verification failed: #{e.class}"), cause: nil
    end

    # Verifies a Homebrew/core bottle against the Sigstore bundle published in its own
    # manifest on GitHub Packages. It makes no request and needs no token: the manifest
    # is downloaded with the bottle.
    #
    # @return [Hash] the verified statement and signing time
    # @raise [MissingAttestationError] when the bottle was published without a bundle
    # @raise [InvalidAttestationError] on any verification failures
    # @raise [UnsupportedTapError] when the bottle is not from Homebrew/core
    #
    # @api private
    sig { params(bottle: Bottle).returns(T::Hash[String, T.untyped]) }
    def self.check_formula_attestation(bottle)
      formula = bottle.resource.owner
      formula = formula.owner if formula.is_a?(SoftwareSpec)
      tap = formula.tap if formula.is_a?(Formula)
      unless tap&.core_tap?
        raise UnsupportedTapError, "#{bottle.name} is not from Homebrew/core, the only tap with verified bottles."
      end

      bundle = bottle.attestation_bundle
      raise MissingAttestationError, "attestation not found: none published with #{bottle.filename}" if bundle.nil?

      verify_core_bottle_bundles([bundle], bottle).last
    end
  end
end
