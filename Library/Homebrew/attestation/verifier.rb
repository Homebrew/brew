# typed: strict
# frozen_string_literal: true

require "openssl"
require "stringio"
require "time"
require "attestation/verifier/bundle"
require "attestation/verifier/certificate"
require "attestation/verifier/identity"
require "attestation/verifier/requirements"
require "attestation/verifier/transparency_log"
require "attestation/verifier/trusted_root"

module Homebrew
  module Attestation
    # Offline verifier for Homebrew's Rekor v1 DSSE bundles, including backfills.
    # OpenSSL handles signatures and certificate paths. Pinned keys and CAs must
    # cover the log's signed integrated time, including their validity window's end.
    # @api private
    module Verifier
      BUNDLE_MEDIA_TYPE = "application/vnd.dev.sigstore.bundle.v0.3+json"
      BACKFILL_MEDIA_TYPE = "application/vnd.dev.sigstore.bundle+json;version=0.2"
      PAYLOAD_TYPE = "application/vnd.in-toto+json"
      STATEMENT_TYPE = "https://in-toto.io/Statement/v1"
      LOG_ENTRY_KIND = "dsse"
      LOG_ENTRY_VERSION = "0.0.1"
      SIGNATURE_DIGEST = "SHA256"
      PAYLOAD_DIGEST = "sha256"
      LOG_HASH_ALGORITHM = "SHA2_256"
      LOG_KEY_FORMAT = "PKIX_ECDSA_P256_SHA_256"
      LOG_KEY_CURVE = "prime256v1"
      json_safe_integer_max = (1 << 53) - 1
      JSON_SAFE_INTEGER_MAX = T.let(json_safe_integer_max.freeze, Integer)
      SHA256_BYTES = 32
      MERKLE_LEAF_PREFIX = "\x00"
      MERKLE_NODE_PREFIX = "\x01"
      CHECKPOINT_KEY_HINT_BYTES = 4
      X509_VERSION_3 = 2
      BASIC_CONSTRAINTS_EXTENSION = "basicConstraints"
      KEY_USAGE_EXTENSION = "keyUsage"
      EXTENDED_KEY_USAGE_EXTENSION = "extendedKeyUsage"
      SUBJECT_ALTERNATIVE_NAME_EXTENSION = "subjectAltName"
      CERTIFICATE_TIMESTAMPS_EXTENSION = "ct_precert_scts"
      LEAF_BASIC_CONSTRAINTS = "CA:FALSE"
      DIGITAL_SIGNATURE_USAGE = "Digital Signature"
      CERTIFICATE_SIGNING_USAGE = "Certificate Sign"
      CODE_SIGNING_USAGE = "Code Signing"
      OIDC_ISSUER_EXTENSION = "1.3.6.1.4.1.57264.1.1"
      OIDC_ISSUER_V2_EXTENSION = "1.3.6.1.4.1.57264.1.8"
      RUNNER_ENVIRONMENT_EXTENSION = "1.3.6.1.4.1.57264.1.11"
      SOURCE_REPOSITORY_EXTENSION = "1.3.6.1.4.1.57264.1.12"
      SOURCE_REPOSITORY_REF_EXTENSION = "1.3.6.1.4.1.57264.1.14"
      SOURCE_REPOSITORY_ID_EXTENSION = "1.3.6.1.4.1.57264.1.15"
      SOURCE_REPOSITORY_OWNER_ID_EXTENSION = "1.3.6.1.4.1.57264.1.17"
      HOSTED_RUNNER_ENVIRONMENT = "github-hosted"
      PREDICATE_TYPE = "https://slsa.dev/provenance/v1"
      URI_GENERAL_NAME_TAG = 6
      TIMESTAMP_VERSION = "\x00"
      CERTIFICATE_TIMESTAMP_SIGNATURE_TYPE = "\x00"
      PRECERTIFICATE_ENTRY_TYPE = "\x00\x01"
      TIMESTAMP_SIGNATURE_ALGORITHM = "\x04\x03" # TLS SHA-256 and ECDSA identifiers.
      TIMESTAMP_BYTES = 8
      LENGTH_PREFIX_BYTES = 2
      PRECERTIFICATE_LENGTH_BYTES = 3
      PRECERTIFICATE_SIZE_LIMIT = T.let(1 << 24, Integer)
      DSSE_PAE_VERSION = "DSSEv1"

      class InclusionProof < T::Struct
        const :log_index, Integer
        const :tree_size, Integer
        const :encoded_root_hash, String
        const :hashes, T::Array[String]
        const :checkpoint, String
      end

      class LogEntry < T::Struct
        const :log_index, Integer
        const :log_id, String
        const :integrated_time, Integer
        const :inclusion_promise, String
        const :inclusion_proof, InclusionProof
        const :body, String
      end

      class Bundle < T::Struct
        const :log_entry, LogEntry
        const :certificate_der, String
        const :payload, String
        const :signature, String
      end

      class ValidityPeriod < T::Struct
        const :start_time, Time
        const :end_time, T.nilable(Time)

        sig { params(time: Time).returns(T::Boolean) }
        def covers?(time)
          expiry = end_time
          time >= start_time && (!expiry || time <= expiry)
        end
      end

      class LogKey < T::Struct
        const :log_id, String
        const :public_key_der, String
        const :validity_period, ValidityPeriod
      end

      class CertificateAuthority < T::Struct
        const :certificates, T::Array[String]
        const :validity_period, ValidityPeriod
      end

      class TrustedRoot < T::Struct
        const :transparency_logs, T::Array[LogKey]
        const :certificate_transparency_logs, T::Array[LogKey]
        const :certificate_authorities, T::Array[CertificateAuthority]
      end

      class Result < T::Struct
        # Provenance fields are opaque JSON preserved for the caller.
        const :statement, T::Hash[String, T.anything]
        const :integrated_time, Time
      end

      # The numeric IDs survive a rename, so another repository cannot take over a trusted name.
      class Policy < T::Struct
        const :repository, String
        const :repository_id, String
        const :owner_id, String
        const :workflows, T::Array[String]
        # Each trusted ref and, if it is no longer signed from, the last time a signature from it is valid.
        const :refs, T::Hash[String, T.nilable(Time)]
      end

      # homebrew-core signed from `master` until `main` became its default branch in 2025. Its
      # workflows stopped accepting `master` on 9 November 2026, so no later signature from it is valid:
      # <https://github.com/Homebrew/homebrew-core/pull/324453>
      core_master_cutoff = Time.utc(2026, 11, 10)
      backfill_cutoff = BACKFILL_CUTOFF.to_time
      policies = [
        Policy.new(repository: HOMEBREW_CORE_REPO, repository_id: "52855516", owner_id: "1503512",
                   workflows:  %w[publish-commit-bottles.yml dispatch-build-bottle.yml dispatch-rebottle.yml
                                  create-replacement-pr.yml],
                   refs:       { "refs/heads/main" => nil, "refs/heads/master" => core_master_cutoff }),
        Policy.new(repository: BACKFILL_REPO, repository_id: "754716714", owner_id: "2314423",
                   workflows:  %w[backfill_signatures.yml],
                   refs:       { "refs/heads/main" => backfill_cutoff, "refs/heads/backfill" => backfill_cutoff }),
      ]
      POLICIES = T.let(policies.freeze, T::Array[Policy])
      @trusted_root = T.let(nil, T.nilable(TrustedRoot))
      @verification_mutex = T.let(Thread::Mutex.new, Thread::Mutex)

      # The payload and signing time of each bundle verified in this process, by its
      # SHA-256 and signing repository: one bundle can attest many bottles.
      sig { returns(T::Hash[[String, String], [String, Time]]) }
      def self.verified_bundles
        @verified_bundles ||= T.let({}, T.nilable(T::Hash[[String, String], [String, Time]]))
      end

      sig { params(bundle: String, digest: String, signing_repo: String).returns(Result) }
      def self.verify(bundle, digest, signing_repo)
        if !HOMEBREW_USING_PORTABLE_RUBY && !supported_json?
          raise VerificationUnavailableError, <<~EOS.chomp
            JSON #{JSON::VERSION} does not meet Homebrew's verification requirements.
            Run `brew vendor-install ruby` and try again.
          EOS
        end

        # Only its repository is known of a third-party tap, so its policy has no IDs, workflows or refs.
        policy = POLICIES.find { |candidate| candidate.repository.casecmp?(signing_repo) } ||
                 Policy.new(repository: signing_repo, repository_id: "", owner_id: "", workflows: [], refs: {})

        payload, integrated_time = @verification_mutex.synchronize do
          verified_bundles[[OpenSSL::Digest::SHA256.hexdigest(bundle), signing_repo]] ||= begin
            verification_bundle = parse_bundle(bundle)
            log_entry = verification_bundle.log_entry
            integrated_time = Time.at(log_entry.integrated_time).utc
            log_public_key = trusted_key(trusted_root.transparency_logs, log_entry.log_id, integrated_time)
            verify_promise(log_entry, log_public_key)
            verify_inclusion(log_entry.body, log_entry.inclusion_proof)
            verify_checkpoint(log_entry.inclusion_proof, log_entry.log_id, log_public_key)
            leaf_certificate = OpenSSL::X509::Certificate.new(verification_bundle.certificate_der)
            certificate_chain = verify_certificate(leaf_certificate, integrated_time)
            verify_sct(leaf_certificate, certificate_chain.fetch(1), integrated_time)
            verify_identity(leaf_certificate, policy, integrated_time)
            verify_dsse(leaf_certificate, verification_bundle.payload, verification_bundle.signature)
            verify_body(log_entry.body, verification_bundle.payload, verification_bundle.signature, leaf_certificate)
            [verification_bundle.payload, integrated_time]
          end
        end
        Result.new(statement: verify_statement(payload, digest), integrated_time:)
      end

      sig { params(condition: T::Boolean, message: String).void }
      def self.check(condition, message)
        raise InvalidAttestationError, "attestation verification failed: #{message}" unless condition
      end
    end
  end
end
