# typed: strict
# frozen_string_literal: true

module Homebrew
  module Attestation
    module Verifier
      sig { returns(TrustedRoot) }
      def self.trusted_root
        @trusted_root ||= parse_trusted_root((HOMEBREW_LIBRARY_PATH/"attestation/trusted_root.json").read)
      end

      sig { params(json: String).returns(TrustedRoot) }
      def self.parse_trusted_root(json)
        parse_json(json, symbolize_names: true) => {
          tlogs: Array => transparency_logs, ctlogs: Array => certificate_logs,
          certificateAuthorities: Array => authorities
        }
        TrustedRoot.new(
          transparency_logs:             parse_log_keys(transparency_logs),
          certificate_transparency_logs: parse_log_keys(certificate_logs),
          certificate_authorities:       authorities.map do |authority|
            authority => { validFor: Hash => validity, certChain: { certificates: Array => certificates } }
            CertificateAuthority.new(
              validity_period: parse_validity_period(validity),
              certificates:    certificates.map do |certificate|
                certificate => { rawBytes: String => raw_certificate }
                raw_certificate.unpack1("m0")
              end,
            )
          end,
        )
      end

      sig { params(entries: T::Array[T.anything]).returns(T::Array[LogKey]) }
      def self.parse_log_keys(entries)
        entries.filter_map do |entry|
          next unless entry in { logId: { keyId: String => log_id }, hashAlgorithm: LOG_HASH_ALGORITHM,
                                 publicKey: { rawBytes: String => public_key, keyDetails: LOG_KEY_FORMAT,
                                              validFor: Hash => validity } }

          LogKey.new(log_id: log_id.unpack1("m0"), public_key_der: public_key.unpack1("m0"),
                     validity_period: parse_validity_period(validity))
        end
      end

      sig { params(value: T.anything).returns(ValidityPeriod) }
      def self.parse_validity_period(value)
        value => { start: String => start_time, **remaining }
        end_time = case expiry = remaining[:end]
        when String then Time.iso8601(expiry)
        when nil then nil
        else raise InvalidAttestationError, "invalid trust validity period"
        end
        ValidityPeriod.new(start_time: Time.iso8601(start_time), end_time:)
      end
    end
  end
end
