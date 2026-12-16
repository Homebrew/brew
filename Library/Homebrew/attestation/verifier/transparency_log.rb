# typed: strict
# frozen_string_literal: true

module Homebrew
  module Attestation
    module Verifier
      sig { params(value: String).returns(Integer) }
      def self.log_integer(value)
        check(value.match?(/\A(?:0|[1-9][0-9]*)\z/), "invalid log integer")
        number = Integer(value, 10)
        check(number <= JSON_SAFE_INTEGER_MAX, "log integer out of range")
        number
      end

      sig { params(log_keys: T::Array[LogKey], log_id: String, integrated_time: Time).returns(OpenSSL::PKey::EC) }
      def self.trusted_key(log_keys, log_id, integrated_time)
        log_keys.each do |log_key|
          next if log_key.log_id != log_id || !log_key.validity_period.covers?(integrated_time)

          public_key = OpenSSL::PKey::EC.new(log_key.public_key_der)
          check(public_key.group.curve_name == LOG_KEY_CURVE, "unsupported log key curve")
          return public_key
        end
        raise InvalidAttestationError, "attestation verification failed: no trusted log key at signing time"
      end

      sig { params(log_entry: LogEntry, public_key: OpenSSL::PKey::EC).void }
      def self.verify_promise(log_entry, public_key)
        # Sorted ASCII keys and integer values are the complete canonical JSON domain here.
        promise = JSON.generate(body: [log_entry.body].pack("m0"),
                                integratedTime: log_entry.integrated_time,
                                logID: log_entry.log_id.unpack1("H*"), logIndex: log_entry.log_index)
        check(log_entry.integrated_time.positive? && log_entry.log_index >= 0, "invalid log time or index")
        check(public_key.verify(SIGNATURE_DIGEST, log_entry.inclusion_promise, promise), "invalid inclusion promise")
      end

      sig { params(body: String, proof: InclusionProof).void }
      def self.verify_inclusion(body, proof)
        # RFC 6962: prefix leaves with 0 and nodes with 1. This index is shard-local,
        # so it need not equal the global index in the signed inclusion promise.
        leaf_index = proof.log_index
        last_leaf_index = proof.tree_size - 1
        check(leaf_index.between?(0, last_leaf_index), "invalid inclusion proof index")
        root_hash = OpenSSL::Digest.digest(SIGNATURE_DIGEST, "#{MERKLE_LEAF_PREFIX}#{body}")
        proof.hashes.each do |sibling_hash|
          check(last_leaf_index.positive? && sibling_hash.bytesize == SHA256_BYTES, "invalid inclusion proof length")
          if leaf_index.odd? || leaf_index == last_leaf_index
            root_hash = OpenSSL::Digest.digest(SIGNATURE_DIGEST, "#{MERKLE_NODE_PREFIX}#{sibling_hash}#{root_hash}")
            while leaf_index.positive? && leaf_index.even?
              leaf_index >>= 1
              last_leaf_index >>= 1
            end
          else
            root_hash = OpenSSL::Digest.digest(SIGNATURE_DIGEST, "#{MERKLE_NODE_PREFIX}#{root_hash}#{sibling_hash}")
          end
          leaf_index >>= 1
          last_leaf_index >>= 1
        end
        check(last_leaf_index.zero? && root_hash == proof.encoded_root_hash.unpack1("m0"),
              "invalid inclusion proof root")
      end

      sig { params(proof: InclusionProof, log_id: String, public_key: OpenSSL::PKey::EC).void }
      def self.verify_checkpoint(proof, log_id, public_key)
        note, signatures = proof.checkpoint.split("\n\n", 2)
        raise InvalidAttestationError, "invalid checkpoint note" if !note || !signatures

        origin, checkpoint_size, checkpoint_root, *extra_lines = note.split("\n")
        # Rekor signed a `Timestamp:` line in its checkpoints until early 2024.
        check(!origin.to_s.empty? && extra_lines.join("\n").match?(/\A(?:Timestamp: \d+)?\z/) &&
              checkpoint_size == proof.tree_size.to_s &&
              checkpoint_root == proof.encoded_root_hash, "checkpoint does not match inclusion proof")
        check(signatures.end_with?("\n"), "invalid checkpoint signatures")
        verified = signatures.lines.map do |line|
          signature_match = %r{\A\u2014 \S+ ([A-Za-z0-9+/=]+)\n\z}.match(line)
          raise InvalidAttestationError, "invalid checkpoint signature line" unless signature_match

          signature = signature_match[1].to_s.unpack1("m0")
          signature.start_with?(log_id.byteslice(0, CHECKPOINT_KEY_HINT_BYTES).to_s) &&
            public_key.verify(SIGNATURE_DIGEST, signature.byteslice(CHECKPOINT_KEY_HINT_BYTES..).to_s, "#{note}\n")
        end
        check(verified.any?, "invalid checkpoint signature")
      end
    end
  end
end
