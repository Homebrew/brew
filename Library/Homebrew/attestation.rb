# typed: strict
# frozen_string_literal: true

require "utils/executable"

require "date"
require "json"
require "utils/popen"
require "utils/github/api"
require "exceptions"
require "system_command"
require "utils/output"

module Homebrew
  module Attestation
    extend SystemCommand::Mixin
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

    # Raised when attestation verification cannot complete due to the GitHub API rate limit.
    #
    # @api private
    class RateLimitExceededError < RuntimeError; end

    # Raised when bottle attestation verification is unsupported for a tap.
    #
    # @api private
    class UnsupportedTapError < RuntimeError; end

    # Raised if attestation verification cannot continue due to missing
    # credentials.
    #
    # @api private
    class GhAuthNeeded < RuntimeError; end

    # Raised if attestation verification cannot continue due to invalid
    # credentials.
    #
    # @api private
    class GhAuthInvalid < RuntimeError; end

    # Raised if attestation verification cannot continue due to `gh`
    # being incompatible with attestations, typically because it's too old.
    #
    # @api private
    class GhIncompatible < RuntimeError; end

    # Returns a path to a suitable `gh` executable for attestation verification.
    #
    # @api private
    sig { returns(Pathname) }
    def self.gh_executable
      @gh_executable ||= T.let(nil, T.nilable(Pathname))
      return @gh_executable if @gh_executable

      # NOTE: We set HOMEBREW_NO_VERIFY_ATTESTATIONS when installing `gh` itself,
      #       to prevent a cycle until installs use the Ruby verifier.
      @gh_executable = with_env(HOMEBREW_NO_VERIFY_ATTESTATIONS: "1") do
        Utils::Executable.ensure!("gh", reason: "verifying attestations", latest: true)
      end
    end

    # Prioritize installing `gh` first if it's in the formula list
    # or check for the existence of the `gh` executable elsewhere.
    #
    # This ensures that a valid version of `gh` is installed before
    # we use it to check the attestations of any other formulae we
    # want to install.
    #
    # @api private
    sig { params(formulae: T::Array[Formula]).returns(T::Array[Formula]) }
    def self.sort_formulae_for_install(formulae)
      if (gh = formulae.find { |f| f.full_name == "gh" })
        [gh] | formulae
      else
        Homebrew::Attestation.gh_executable
        formulae
      end
    end

    # Listed attestation bundles as JSON lines, keyed by bottle SHA-256 and
    # then by organisation; an empty array means the organisation holds none.
    #
    # @api private
    sig { returns(T::Hash[String, T::Hash[String, T::Array[String]]]) }
    def self.prefetched_bundles
      @prefetched_bundles ||= T.let({}, T.nilable(T::Hash[String, T::Hash[String, T::Array[String]]]))
    end

    # Lists the formulae's homebrew-core bottle attestations in bulk so that
    # `check_attestation` can verify them offline. Failures are only logged:
    # an unlisted bottle is looked up online as before.
    #
    # @api private
    sig { params(formulae: T::Array[Formula]).void }
    def self.prefetch(formulae)
      return unless Homebrew::EnvConfig.verify_attestations?
      return if Homebrew::EnvConfig.no_github_api?
      return if GitHub::API.credentials.blank?

      digests = formulae.filter_map do |formula|
        bottle = formula.bottle if formula.tap&.core_tap?
        bottle.resource.checksum&.hexdigest if bottle
      end
      digests = digests.uniq - prefetched_bundles.keys
      return if digests.empty?

      [HOMEBREW_CORE_REPO, BACKFILL_REPO].each do |signing_repo|
        organisation = signing_organisation(signing_repo)
        listed = bulk_list_bundles(organisation, digests)
        digests.each do |digest|
          lines = listed[digest]
          # A digest held only as `bundle_url` attestations stays unrecorded and is looked up online.
          next if lines && lines.empty?

          (prefetched_bundles[digest] ||= {})[organisation] = lines || []
        end
        digests -= listed.keys
        break if digests.empty?
      end
    rescue GitHub::API::Error, JSON::ParserError => e
      odebug "Failed to list attestations in bulk: #{e}"
    end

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

    # Verifies the given bottle against a cryptographic attestation of build provenance.
    #
    # The provenance is verified as originating from `signing_repository`, which is a `String`
    # that should be formatted as a GitHub `owner/repository`.
    #
    # A bundle listed by `prefetch` is verified with `verify_bundle`, so it must also come
    # from one of the workflows and refs in that repository's trust policy. Otherwise `gh`
    # verifies the repository alone.
    #
    # @return [Hash] the JSON-decoded response.
    # @raise [GhAuthNeeded] on any authentication failures
    # @raise [InvalidAttestationError] on any verification failures
    #
    # @api private
    sig {
      params(bottle: Bottle, signing_repo: String, subject: T.nilable(String)).returns(T::Hash[String, T.untyped])
    }
    def self.check_attestation(bottle, signing_repo, subject = nil)
      cmd = ["attestation", "verify", bottle.cached_download, "--repo", signing_repo, "--format",
             "json"]

      # Fail early if we have no credentials. The command below invariably
      # fails without them, so this saves us an unnecessary subshell.
      credentials = GitHub::API.credentials
      raise GhAuthNeeded, "missing credentials" if credentials.blank?

      digest = Downloadable.verification_cache.sha256(bottle.cached_download)
      if bottle.resource.checksum&.hexdigest != digest
        raise InvalidAttestationError, "#{bottle.filename} does not match its formula checksum"
      end

      attestations = if (lines = prefetched_bundle_lines(bottle, digest, signing_organisation(signing_repo)))
        count = Utils.pluralize("listed attestation", lines.count, include_count: true)
        odebug "Verifying #{bottle.filename} against #{count} from #{signing_repo}"
        return verify_bottle_bundles(lines, digest, bottle.filename, signing_repo, subject).last
      else
        begin
          result = system_command!(gh_executable, args: cmd,
                                   env: { "GH_TOKEN" => credentials, "GH_HOST" => "github.com" },
                                   secrets: [credentials], print_stderr: false, chdir: HOMEBREW_TEMP)
        rescue ErrorDuringExecution => e
          if e.exitstatus == 1 && e.stderr.include?("unknown command")
            raise GhIncompatible, "gh CLI is incompatible with attestations"
          end

          # Even if we have credentials, they may be invalid or malformed.
          if e.exitstatus == 4 || e.stderr.include?("HTTP 401: Bad credentials")
            raise GhAuthInvalid, "invalid credentials"
          end

          if e.stderr.match?(/HTTP (?:403|429)\b.*(?:API rate limit exceeded|exceeded a secondary rate limit)/)
            raise RateLimitExceededError, "GitHub API rate limit exceeded: #{e}"
          end

          # The API used to return 404 but now can return 200 with an empty array.
          # We match the no attestation case precisely as there are similarly worded errors.
          if e.stderr.include?("HTTP 404: Not Found") || e.stderr.match?(/: no attestations found\R/)
            raise MissingAttestationError, "attestation not found: #{e}"
          end

          raise InvalidAttestationError, "attestation verification failed: #{e}"
        end

        begin
          JSON.parse(result.stdout)
        rescue JSON::ParserError
          raise InvalidAttestationError, "attestation verification returned malformed JSON"
        end
      end

      # `gh attestation verify` returns a JSON array of one or more results,
      # for all attestations that match the input's digest. We want to additionally
      # filter these down to just the attestation whose subject(s) contain the bottle's name.
      subject = bottle.filename.to_s if subject.blank?

      attestation = attestations.find { |a| attests_bottle?(a, digest, bottle.filename, signing_repo, subject) }

      raise InvalidAttestationError, "no attestation matches subject: #{subject}" if attestation.blank?

      attestation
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
    # trust policy or, failing that, the backfill's. `check_core_attestation` only
    # tries the backfill for a bottle homebrew-core has not attested, which bundles
    # in hand cannot show, so a bundle that either policy accepts verifies here.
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

    # The listed bundles to verify the bottle against, or `nil` to look the
    # attestation up online.
    #
    # @raise [MissingAttestationError] when this organisation was listed empty and another has bundles
    #
    # @api private
    sig { params(bottle: Bottle, digest: String, organisation: String).returns(T.nilable(T::Array[String])) }
    def self.prefetched_bundle_lines(bottle, digest, organisation)
      bundles = prefetched_bundles.fetch(digest, {})
      lines = bundles[organisation]
      return if lines.nil?
      return lines unless lines.empty?

      # Leave digests no organisation holds to the online lookup in case the
      # listing was incomplete.
      return if bundles.values.all?(&:empty?)

      raise MissingAttestationError,
            "attestation not found: none listed from #{organisation} for #{bottle.filename}"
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

    ATTESTATION_MAX_RETRIES = 5

    # Verifies a bottle against the attestation model for the formula's tap.
    #
    # @return [Hash] the JSON-decoded response
    # @raise [GhAuthNeeded] on any authentication failures
    # @raise [InvalidAttestationError] on any verification failures
    # @raise [UnsupportedTapError] when the bottle's tap cannot be attested safely
    #
    # @api private
    sig { params(bottle: Bottle).returns(T::Hash[String, T.untyped]) }
    def self.check_formula_attestation(bottle)
      formula = bottle.resource.owner
      formula = formula.owner if formula.is_a?(SoftwareSpec)
      unless formula.is_a?(Formula)
        raise UnsupportedTapError, "bottle is not associated with a formula tap."
      end

      tap = formula.tap
      if tap.nil?
        raise UnsupportedTapError,
              "#{formula.full_name} is not from a tap with supported bottle attestations."
      end
      return check_core_attestation(bottle) if tap.core_tap?

      if tap.custom_remote?
        raise UnsupportedTapError,
              "#{formula.full_name} is from #{tap.name}, which uses a non-default " \
              "remote and cannot be attested safely."
      end

      signing_repo = tap.remote_repository
      if signing_repo.blank?
        raise UnsupportedTapError,
              "#{formula.full_name} is from #{tap.name}, which does not resolve " \
              "to a GitHub repository for attestation verification."
      end

      return check_core_attestation(bottle) if signing_repo == HOMEBREW_CORE_REPO

      check_attestation(bottle, signing_repo)
    end

    # Verifies the given bottle against a cryptographic attestation of build provenance
    # from homebrew-core's CI, falling back on a "backfill" attestation for older bottles.
    #
    # The bundle published in the bottle's own manifest is verified offline, with no `gh`,
    # token or request. Only a bottle published without one is looked up with
    # `check_attestation`.
    #
    # @return [Hash] the JSON-decoded response
    # @raise [GhAuthNeeded] on any authentication failures
    # @raise [InvalidAttestationError] on any verification failures
    #
    # @api private
    sig { params(bottle: Bottle).returns(T::Hash[String, T.untyped]) }
    def self.check_core_attestation(bottle)
      if (published_bundle = bottle.attestation_bundle)
        return verify_core_bottle_bundles([published_bundle], bottle).last
      end

      begin
        # Ideally, we would also constrain the signing workflow here, but homebrew-core
        # currently uses multiple signing workflows to produce bottles
        # (e.g. `dispatch-build-bottle.yml`, `dispatch-rebottle.yml`, etc.).
        #
        # We could check each of these (1) explicitly (slow), (2) by generating a pattern
        # to pass into `--cert-identity-regex` (requires us to build up a Go-style regex),
        # or (3) by checking the resulting JSON for the expected signing workflow.
        #
        # Long term, we should probably either do (3) *or* switch to a single reusable
        # workflow, which would then be our sole identity. However, GitHub's
        # attestations currently do not include reusable workflow state by default.
        attestation = check_attestation bottle, HOMEBREW_CORE_REPO
        return attestation
      rescue MissingAttestationError
        odebug "falling back on backfilled attestation for #{bottle.filename}"

        # `gh` is not given a signing workflow for backfill signatures because
        # some backfilled bottle signatures were signed from the 'backfill'
        # branch, and others from 'main' of trailofbits/homebrew-brew-verify
        # so the signing workflow is slightly different which causes some bottles to incorrectly
        # fail when checking their attestation. This shouldn't meaningfully affect security
        # because if somehow someone could generate false backfill attestations
        # from a different workflow we will still catch it because the
        # attestation would have been generated after our cutoff date.
        backfill_attestation = check_attestation bottle, BACKFILL_REPO, backfill_subject(bottle)
        timestamp = backfill_attestation.dig("verificationResult", "verifiedTimestamps",
                                             0, "timestamp")

        raise InvalidAttestationError, "backfill attestation is missing verified timestamp" if timestamp.nil?

        if DateTime.parse(timestamp) > BACKFILL_CUTOFF
          raise InvalidAttestationError, "backfill attestation post-dates cutoff"
        end
      end

      backfill_attestation
    rescue InvalidAttestationError
      # Publishing verified the published bundle as this does, so no lookup can replace one that is rejected.
      raise if bottle.attestation_bundle

      @attestation_retry_count ||= T.let(Hash.new(0), T.nilable(T::Hash[Bottle, Integer]))
      raise if @attestation_retry_count[bottle] >= ATTESTATION_MAX_RETRIES

      # Retry online rather than against listed bundles that did not verify.
      prefetched_bundles.delete(Downloadable.verification_cache.sha256(bottle.cached_download))

      sleep_time = 3 ** @attestation_retry_count[bottle]
      opoo "Failed to verify attestation. Retrying in #{sleep_time}s..."
      sleep sleep_time if ENV["HOMEBREW_TESTS"].blank?
      @attestation_retry_count[bottle] += 1
      retry
    end
  end
end
