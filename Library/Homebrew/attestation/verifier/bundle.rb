# typed: strict
# frozen_string_literal: true

module Homebrew
  module Attestation
    module Verifier
      sig { params(json: String, symbolize_names: T::Boolean).returns(T.anything) }
      def self.parse_json(json, symbolize_names: false)
        # Require patched duplicate-key error handling before parsing (CVE-2026-33210).
        # TODO: Remove this check and MINIMUM_JSON_VERSION once Homebrew pins portable Ruby with JSON >= 2.19.2.
        check(Gem::Version.new(JSON::VERSION) >= MINIMUM_JSON_VERSION, "requires JSON >= #{MINIMUM_JSON_VERSION}")
        JSON.parse(json, allow_duplicate_key: false, symbolize_names:)
      end

      sig { params(bundle: String).returns(Bundle) }
      def self.parse_bundle(bundle)
        # This exact form is the input specification, not a permissive format probe.
        parse_json(bundle, symbolize_names: true) => {
          mediaType:            BUNDLE_MEDIA_TYPE | BACKFILL_MEDIA_TYPE,
          verificationMaterial: {
            tlogEntries:               [{
              logIndex:          String => log_index,
              logId:             { keyId: String => log_id, **nil },
              kindVersion:       { kind: LOG_ENTRY_KIND, version: LOG_ENTRY_VERSION, **nil },
              integratedTime:    String => integrated_time,
              inclusionPromise:  { signedEntryTimestamp: String => inclusion_promise, **nil },
              inclusionProof:    {
                logIndex: String => proof_index, rootHash: String => root_hash, treeSize: String => tree_size,
                hashes: Array => proof_hashes, checkpoint: { envelope: String => checkpoint, **nil }, **nil
              },
              canonicalizedBody: String => body,
              **nil
            }],
            timestampVerificationData: {},
            **certificate
          },
          dsseEnvelope:         {
            payload: String => payload, payloadType: PAYLOAD_TYPE,
            signatures: [{ sig: String => signature, **nil }], **nil
          },
          **nil
        }
        certificate => { certificate: { rawBytes: String, **nil }, **nil } |
                       { x509CertificateChain: { certificates: [{ rawBytes: String, **nil }], **nil }, **nil }
        raw_certificate = certificate.dig(:certificate, :rawBytes) ||
                          certificate.fetch(:x509CertificateChain).fetch(:certificates).fetch(0).fetch(:rawBytes)
        Bundle.new(
          log_entry:       LogEntry.new(
            log_index: log_integer(log_index), log_id: log_id.unpack1("m0"),
            integrated_time: log_integer(integrated_time),
            inclusion_promise: inclusion_promise.unpack1("m0"),
            body: body.unpack1("m0"), inclusion_proof: InclusionProof.new(
              log_index: log_integer(proof_index), tree_size: log_integer(tree_size),
              encoded_root_hash: root_hash, checkpoint: checkpoint, hashes: proof_hashes.map do |encoded_hash|
                encoded_hash => String
                encoded_hash.unpack1("m0")
              end
            )
          ),
          certificate_der: raw_certificate.unpack1("m0"),
          payload:         payload.unpack1("m0"),
          signature:       signature.unpack1("m0"),
        )
      end

      sig { params(leaf_certificate: OpenSSL::X509::Certificate, payload: String, signature: String).void }
      def self.verify_dsse(leaf_certificate, payload, signature)
        pre_authentication_encoding = "#{DSSE_PAE_VERSION} #{PAYLOAD_TYPE.bytesize} #{PAYLOAD_TYPE} " \
                                      "#{payload.bytesize} #{payload}"
        check(leaf_certificate.public_key.verify(SIGNATURE_DIGEST, signature, pre_authentication_encoding),
              "invalid DSSE signature")
      end

      sig { params(body: String, payload: String, signature: String, leaf_certificate: OpenSSL::X509::Certificate).void }
      def self.verify_body(body, payload, signature, leaf_certificate)
        parse_json(body, symbolize_names: true) => Hash => logged_entry
        logged_entry.fetch(:spec).delete(:envelopeHash) # Hash of unavailable, uncanonicalised upload bytes.
        logged_entry => {
          apiVersion: LOG_ENTRY_VERSION, kind: LOG_ENTRY_KIND,
          spec: {
            payloadHash: { algorithm: PAYLOAD_DIGEST, value: String => payload_hash, **nil },
            signatures: [{ signature: String => logged_signature, verifier: String => logged_certificate, **nil }],
            **nil
          }, **nil
        }
        check(payload_hash == OpenSSL::Digest::SHA256.hexdigest(payload) &&
              logged_signature == [signature].pack("m0") &&
              logged_certificate == [leaf_certificate.to_pem].pack("m0"),
              "log body does not match envelope")
      end

      sig { params(payload: String, digest: String).returns(T::Hash[String, T.anything]) }
      def self.verify_statement(payload, digest)
        check(digest.match?(/\A[0-9a-f]{#{SHA256_BYTES * 2}}\z/i), "expected a SHA-256 digest")
        parse_json(payload) => Hash => statement
        statement.fetch("_type") => String => statement_type
        check(statement_type == STATEMENT_TYPE, "expected in-toto v1 statement")
        check(statement["predicateType"] == PREDICATE_TYPE, "expected SLSA provenance v1 predicate")
        statement.fetch("subject") => Array => subjects
        matches = subjects.map do |subject|
          subject => Hash => subject_fields
          subject_fields.fetch("digest") => Hash => subject_digests
          check(!subject_digests.empty?, "missing subject digest")
          subject_digests[PAYLOAD_DIGEST] == digest.downcase
        end
        check(matches.any?, "None of in-toto subjects matches artifact")
        statement
      end
    end
  end
end
