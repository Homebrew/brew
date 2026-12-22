# typed: strict
# frozen_string_literal: true

module Homebrew
  module API
    JWSSignature = T.type_alias { T::Hash[String, T.any(String, T::Hash[String, String])] }

    sig {
      params(json_data: T::Hash[String, T.untyped])
        .returns([T::Boolean, T.any(String, T::Array[T.untyped], T::Hash[String, T.untyped])])
    }
    private_class_method def self.verify_and_parse_jws(json_data)
      homebrew_signature = homebrew_jws_signature(json_data)
      return false, "key not found" if homebrew_signature.nil?

      payload = json_data["payload"].to_s
      error = verify_jws_signature(homebrew_signature["protected"].to_s, homebrew_signature["signature"].to_s,
                                   payload)
      return false, error if error

      [true, JSON.parse(payload, freeze: true)]
    end

    sig { params(json_data: T::Hash[String, T.untyped]).returns(T.nilable(JWSSignature)) }
    private_class_method def self.homebrew_jws_signature(json_data)
      signatures = json_data["signatures"]
      return unless signatures.is_a?(Array)

      signatures.grep(Hash).find do |signature|
        header = signature["header"]
        header.is_a?(Hash) && header["kid"] == "homebrew-1"
      end
    end

    # Returns a short error description or `nil` if the signature verifies.
    sig { params(protected_b64: String, signature_b64: String, payload: String).returns(T.nilable(String)) }
    private_class_method def self.verify_jws_signature(protected_b64, signature_b64, payload)
      header = JSON.parse(urlsafe_decode64(protected_b64))
      if !header.is_a?(Hash) || header["alg"] != "PS512" || header["b64"] != false # NOTE: nil has a meaning of true
        return "invalid algorithm"
      end

      require "openssl"

      pubkey = OpenSSL::PKey::RSA.new(jws_public_key_pem)
      return "signature mismatch" unless pubkey.verify_pss("SHA512",
                                                           urlsafe_decode64(signature_b64),
                                                           "#{protected_b64}.#{payload}",
                                                           salt_length: :digest,
                                                           mgf1_hash:   "SHA512")

      nil
    end

    sig { returns(String) }
    private_class_method def self.jws_public_key_pem
      (HOMEBREW_LIBRARY_PATH/"api/homebrew-1.pem").read
    end

    sig { params(value: String).returns(String) }
    private_class_method def self.urlsafe_decode64(value)
      value.tr("-_", "+/").ljust((value.length + 3) & ~3, "=").unpack1("m0")
    end
  end
end
