# typed: strict
# frozen_string_literal: true

module Homebrew
  module Attestation
    module Verifier
      sig { params(leaf_certificate: OpenSSL::X509::Certificate, integrated_time: Time).returns(T::Array[OpenSSL::X509::Certificate]) }
      def self.verify_certificate(leaf_certificate, integrated_time)
        constraints = leaf_certificate.extensions.find { |extension| extension.oid == BASIC_CONSTRAINTS_EXTENSION }
        key_usage = leaf_certificate.extensions.find do |extension|
          extension.oid == KEY_USAGE_EXTENSION
        end&.value.to_s.split(", ")
        check(leaf_certificate.version == X509_VERSION_3 &&
              (!constraints || (constraints.critical? && constraints.value == LEAF_BASIC_CONSTRAINTS &&
              key_usage.none?(CERTIFICATE_SIGNING_USAGE))), "expected a leaf certificate")
        check(key_usage.include?(DIGITAL_SIGNATURE_USAGE), "missing digital signature key usage")
        check(leaf_certificate.extensions.any? do |extension|
          extension.oid == EXTENDED_KEY_USAGE_EXTENSION && extension.value.split(", ").include?(CODE_SIGNING_USAGE)
        end, "missing code signing extended key usage")
        certificate_store = OpenSSL::X509::Store.new
        intermediates = T.let([], T::Array[OpenSSL::X509::Certificate])
        trusted_root.certificate_authorities.each do |authority|
          next unless authority.validity_period.covers?(integrated_time)

          certificate_chain = authority.certificates.map { |certificate| OpenSSL::X509::Certificate.new(certificate) }
          certificate_store.add_cert(certificate_chain.fetch(-1))
          intermediates.concat(certificate_chain.first(certificate_chain.length - 1))
        end
        verification_context = OpenSSL::X509::StoreContext.new(certificate_store, leaf_certificate, intermediates)
        verification_context.time = integrated_time
        check(verification_context.verify, "invalid Fulcio certificate chain or signing time")
        verification_context.chain || raise(InvalidAttestationError, "missing verified certificate chain")
      end

      sig { params(leaf_certificate: OpenSSL::X509::Certificate, issuer_certificate: OpenSSL::X509::Certificate, integrated_time: Time).void }
      def self.verify_sct(leaf_certificate, issuer_certificate, integrated_time)
        extension = leaf_certificate.extensions.find { |candidate| candidate.oid == CERTIFICATE_TIMESTAMPS_EXTENSION }
        raise InvalidAttestationError, "missing SCT" unless extension

        OpenSSL::ASN1.decode(extension.value_der) => OpenSSL::ASN1::OctetString => timestamp_octets
        timestamp_octets.value => String => timestamp_bytes
        timestamp_list = StringIO.new(timestamp_bytes)
        timestamp_list_length = read_bytes(timestamp_list, LENGTH_PREFIX_BYTES).unpack1("n")
        check(timestamp_list_length == timestamp_bytes.bytesize - LENGTH_PREFIX_BYTES,
              "invalid SCT list length")
        precertificate = leaf_certificate.dup
        # RFC 6962 precertificate signatures cover the TBS without the SCT extension.
        precertificate.extensions = leaf_certificate.extensions.reject do |candidate|
          candidate.oid == CERTIFICATE_TIMESTAMPS_EXTENSION
        end
        # Force re-encoding: to_der can retain the SCT in OpenSSL's cached body.
        certificate_body = precertificate.tbs_bytes
        check(certificate_body.bytesize < PRECERTIFICATE_SIZE_LIMIT, "SCT certificate too large")
        timestamp_count = 0
        until timestamp_list.eof?
          certificate_timestamp = StringIO.new(read_length_prefixed(timestamp_list))
          check(read_bytes(certificate_timestamp, TIMESTAMP_VERSION.bytesize) == TIMESTAMP_VERSION,
                "unsupported SCT version")
          log_id = read_bytes(certificate_timestamp, SHA256_BYTES)
          timestamp = read_bytes(certificate_timestamp, TIMESTAMP_BYTES)
          extensions = read_length_prefixed(certificate_timestamp)
          signature_algorithm = read_bytes(certificate_timestamp, TIMESTAMP_SIGNATURE_ALGORITHM.bytesize)
          check(signature_algorithm == TIMESTAMP_SIGNATURE_ALGORITHM, "unsupported SCT signature algorithm")
          signature = read_length_prefixed(certificate_timestamp)
          check(certificate_timestamp.eof?, "trailing SCT bytes")
          certificate_length = [certificate_body.bytesize].pack("N").byteslice(-PRECERTIFICATE_LENGTH_BYTES,
                                                                               PRECERTIFICATE_LENGTH_BYTES)
          issuer_key_hash = OpenSSL::Digest.digest(SIGNATURE_DIGEST, issuer_certificate.public_key.public_to_der)
          signed_timestamp = "#{TIMESTAMP_VERSION}#{CERTIFICATE_TIMESTAMP_SIGNATURE_TYPE}" \
                             "#{timestamp}#{PRECERTIFICATE_ENTRY_TYPE}#{issuer_key_hash}" \
                             "#{certificate_length}#{certificate_body}#{[extensions.bytesize].pack("n")}#{extensions}"
          check(trusted_key(trusted_root.certificate_transparency_logs, log_id, integrated_time)
                .verify(SIGNATURE_DIGEST, signature, signed_timestamp), "invalid SCT signature")
          timestamp_count += 1
        end
        check(timestamp_count.positive?, "missing SCT")
      end

      sig { params(stream: StringIO, length: Integer).returns(String) }
      def self.read_bytes(stream, length)
        bytes = stream.read(length)
        raise InvalidAttestationError, "truncated SCT" if !bytes || bytes.bytesize != length

        bytes
      end

      sig { params(stream: StringIO).returns(String) }
      def self.read_length_prefixed(stream)
        read_bytes(stream, read_bytes(stream, LENGTH_PREFIX_BYTES).unpack1("n"))
      end
    end
  end
end
