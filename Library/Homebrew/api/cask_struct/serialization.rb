# typed: strict
# frozen_string_literal: true

module Homebrew
  module API
    class CaskStruct
      sig { returns(T::Hash[String, T.untyped]) }
      def serialize
        hash = self.class.decorator.all_props.filter_map do |prop|
          next if PREDICATES.any? { |predicate| prop == :"#{predicate}_present" }

          [prop.to_s, send(prop)]
        end.to_h

        hash["raw_artifacts"] = ::Utils.deep_compact_blank(raw_artifacts.map do |artifact|
          serialize_artifact_args(artifact)
        end, compact_zero: false, compact_false: false)

        hash = ::Utils.deep_stringify_symbols(hash)
        raw_artifacts = hash["raw_artifacts"]
        hash = ::Utils.deep_compact_blank(hash)
        hash["raw_artifacts"] = raw_artifacts if raw_artifacts.present?
        hash
      end

      sig { params(hash: T::Hash[String, T.untyped]).returns(CaskStruct) }
      def self.deserialize(hash)
        hash = ::Utils.deep_unstringify_symbols(hash)

        PREDICATES.each do |name|
          source_value = case name
          when :auto_updates then hash["auto_updates"]
          when :caveats      then hash["raw_caveats"]
          when :conflicts    then hash["conflicts_with_args"]
          when :desc         then hash["desc"]
          when :homepage     then hash["homepage"]
          else                    hash["#{name}_args"]
          end

          hash["#{name}_present"] = source_value.present?
        end

        hash["raw_artifacts"] = if (raw_artifacts = hash["raw_artifacts"])
          raw_artifacts.map { |artifact| deserialize_artifact_args(artifact) }
        end

        from_hash(hash)
      end

      sig { params(artifact: ArtifactArgs).returns(T::Array[T.untyped]) }
      def serialize_artifact_args(artifact)
        key, args, kwargs, block = artifact

        # We can't serialize Procs, so always use an empty block placeholder to be deserialized as `proc {}`.
        block = EMPTY_BLOCK_PLACEHOLDER unless block.nil?

        [key, args, kwargs, block]
      end

      # Format artifact args pairs into proper [key, args, kwargs, block] format since serialization removed blanks.
      sig {
        params(
          args: T.any(
            [Symbol],
            [Symbol, T::Array[T.anything]],
            [Symbol, T::Hash[Symbol, T.anything]],
            [Symbol, Symbol],
            [Symbol, T::Array[T.anything], T::Hash[Symbol, T.anything]],
            [Symbol, T::Array[T.anything], Symbol],
            [Symbol, T::Hash[Symbol, T.anything], Symbol],
            [Symbol, T::Array[T.anything], T::Hash[Symbol, T.anything], Symbol],
          ),
        ).returns(ArtifactArgs)
      }
      def self.deserialize_artifact_args(args)
        case args
        in [key]                                                        then [key, [], {}, nil]
        in [key, Array => array]                                        then [key, array, {}, nil]
        in [key, Hash => hash]                                          then [key, [], hash, nil]
        in [key, EMPTY_BLOCK_PLACEHOLDER]                               then [key, [], {}, EMPTY_BLOCK]
        in [key, Array => array, Hash => hash]                          then [key, array, hash, nil]
        in [key, Array => array, EMPTY_BLOCK_PLACEHOLDER]               then [key, array, {}, EMPTY_BLOCK]
        in [key, Hash => hash, EMPTY_BLOCK_PLACEHOLDER]                 then [key, [], hash, EMPTY_BLOCK]
        in [key, Array => array, Hash => hash, EMPTY_BLOCK_PLACEHOLDER] then [key, array, hash, EMPTY_BLOCK]
        else
          # The block argument should only ever be EMPTY_BLOCK_PLACEHOLDER or nil, so we should never reach this case.
          raise "Invalid artifact args: #{args.inspect}"
        end
      end
    end
  end
end
