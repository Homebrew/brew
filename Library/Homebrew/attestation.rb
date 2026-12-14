# typed: strict
# frozen_string_literal: true

require "date"
require "json"
require "utils/popen"
require "utils/github/api"
require "exceptions"
require "utils/output"

module Homebrew
  module Attestation
    extend Utils::Output::Mixin

    # @api private
    HOMEBREW_CORE_REPO = "Homebrew/homebrew-core"

    # @api private
    BACKFILL_REPO = "trailofbits/homebrew-brew-verify"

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

    # Few enough for GitHub to list every attestation of: it lists no more than
    # a page of the newest and gives no cursor for the rest.
    #
    # @api private
    BULK_LIST_MAX_DIGESTS = 32

    # @api private
    BULK_LIST_PAGE_SIZE = 100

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

    # Returns inline bundles as JSON lines keyed by digest; a digest held only
    # as `bundle_url` attestations maps to an empty array. GitHub lists an
    # attestation of several of the digests for one of them alone, so a bundle
    # is returned for each of the digests its statement names.
    #
    # @api private
    sig { params(organisation: String, digests: T::Array[String]).returns(T::Hash[String, T::Array[String]]) }
    def self.bulk_list_bundles(organisation, digests)
      url = "#{GitHub::API_URL}/orgs/#{organisation}/attestations/bulk-list?per_page=#{BULK_LIST_PAGE_SIZE}"
      bundles = {}
      slices = digests.each_slice(BULK_LIST_MAX_DIGESTS).to_a
      while (slice = slices.shift)
        data = { subject_digests: slice.map { |digest| "sha256:#{digest}" } }
        response = begin
          GitHub::API.open_rest(url, data:, request_method: :POST)
        rescue GitHub::API::HTTPNotFoundError
          # How GitHub answers if the organisation has an attestation of none of the digests.
          nil
        end
        next unless response.is_a?(Hash)

        matches = 0
        listed = response["attestations_subject_digests"]
        listed = {} unless listed.is_a?(Hash)
        listed.each do |subject_digest, attestations|
          next if !attestations.is_a?(Array) || attestations.empty?

          listed_digest = subject_digest.to_s.delete_prefix("sha256:")
          bundles[listed_digest] ||= []
          attestations.each do |attestation|
            bundle = attestation["bundle"] if attestation.is_a?(Hash)
            next unless bundle.is_a?(Hash)

            attested_digests = begin
              JSON.parse(bundle.dig("dsseEnvelope", "payload").to_s.unpack1("m"))
                  .fetch("subject")
                  .map { |subject| subject.dig("digest", "sha256") }
            rescue JSON::ParserError, KeyError, TypeError, NoMethodError
              []
            end
            line = JSON.generate(bundle)
            [listed_digest, *(digests & attested_digests)].uniq.each do |digest|
              lines = (bundles[digest] ||= [])
              lines << line if lines.exclude?(line)
              matches += 1 if slice.include?(digest)
            end
          end
        end
        # A listing near a full page may have been cut short, so each half is listed again.
        if matches > BULK_LIST_PAGE_SIZE / 2 && slice.size > 1
          slices.unshift(*slice.each_slice(slice.size.fdiv(2).ceil))
        end
      end
      bundles
    end

    # @api private
    sig { params(signing_repo: String).returns(String) }
    def self.signing_organisation(signing_repo) = signing_repo.split("/").fetch(0)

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
        Digest::SHA256.hexdigest(bottle.url)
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
