# typed: strict
# frozen_string_literal: true

module Homebrew
  module API
    class FormulaStruct
      sig { params(bottle_tag: ::Utils::Bottles::Tag).returns(T.nilable(T::Hash[String, T.untyped])) }
      def serialize_bottle(bottle_tag: ::Utils::Bottles.tag)
        bottle_collector = ::Utils::Bottles::Collector.new
        bottle_checksums.each do |bottle_info|
          bottle_info = bottle_info.dup
          cellar = bottle_info.delete(:cellar) || :any
          manifest_sha256 = bottle_info.delete(:manifest_sha256)
          tag = bottle_info.keys.fetch(0)
          checksum = T.cast(bottle_info.values.first, String)

          bottle_collector.add(
            ::Utils::Bottles::Tag.from_symbol(tag),
            checksum:          Checksum.new(checksum),
            cellar:,
            manifest_checksum: (Checksum.new(manifest_sha256.to_s) if manifest_sha256),
          )
        end
        return unless (bottle_spec = bottle_collector.specification_for(bottle_tag))

        tag = (bottle_spec.tag if bottle_spec.tag != bottle_tag)
        cellar = (bottle_spec.cellar if bottle_spec.cellar != DEFAULT_CELLAR)

        bottle_hash = {
          "bottle_tag"      => tag&.to_sym,
          "bottle_cellar"   => cellar,
          "bottle_checksum" => bottle_spec.checksum.to_s,
        }
        if (manifest_checksum = bottle_spec.manifest_checksum)
          bottle_hash["bottle_manifest_checksum"] = manifest_checksum.to_s
        end
        bottle_hash
      end

      sig { params(bottle_tag: ::Utils::Bottles::Tag).returns(T::Hash[String, T.untyped]) }
      def serialize(bottle_tag: ::Utils::Bottles.tag)
        hash = self.class.decorator.all_props.filter_map do |prop|
          next if PREDICATES.any? { |predicate| prop == :"#{predicate}_present" }
          next if SKIP_SERIALIZATION.include?(prop)

          [prop.to_s, send(prop)]
        end.to_h

        if (bottle_hash = serialize_bottle(bottle_tag:))
          hash = hash.merge(bottle_hash)
        end

        hash = ::Utils.deep_stringify_symbols(hash)

        service_args = hash["service_args"]
        hash = ::Utils.deep_compact_blank(hash)

        # service_args may have falsey values that we don't want to remove, like `keep_alive successful_exit: false`
        hash["service_args"] = service_args if service_args&.any?

        hash
      end

      sig { params(hash: T::Hash[String, T.untyped], bottle_tag: ::Utils::Bottles::Tag).returns(FormulaStruct) }
      def self.deserialize(hash, bottle_tag: ::Utils::Bottles.tag)
        hash = ::Utils.deep_unstringify_symbols(hash)

        # Items that don't follow the `hash["foo_present"] = hash["foo_args"].present?` pattern are overridden below
        PREDICATES.each do |name|
          hash["#{name}_present"] = hash["#{name}_args"].present?
        end

        hash["service_run_present"] ||= hash["service_run_kwargs"].present?
        hash["service_present"] ||= hash["service_run_present"] || hash["service_name_present"]

        if (bottle_checksum = hash["bottle_checksum"])
          tag = hash.fetch("bottle_tag", bottle_tag.to_sym)
          cellar = hash.fetch("bottle_cellar", DEFAULT_CELLAR)

          hash["bottle_present"] = true
          hash["bottle_checksums"] = [
            { cellar: cellar, manifest_sha256: hash["bottle_manifest_checksum"], tag => bottle_checksum }.compact,
          ]
        else
          hash["bottle_present"] = false
        end

        # *_url_args need to be in [String, Hash] format, but the hash may have been dropped if empty
        SPECS.each do |key|
          if (url_args = hash["#{key}_url_args"])
            hash["#{key}_present"] = true
            hash["#{key}_url_args"] = format_arg_pair(url_args, last: {})
          else
            hash["#{key}_present"] = false
          end

          next unless (uses_from_macos = hash["#{key}_uses_from_macos"])

          hash["#{key}_uses_from_macos"] = uses_from_macos.map do |args|
            format_arg_pair(args, last: {})
          end
        end

        hash["conflicts"] = if (conflicts = hash["conflicts"])
          conflicts.map { |conflict| format_arg_pair(conflict, last: {}) }
        end

        from_hash(hash)
      end

      # Format argument pairs into proper [first, last] format if serialization has removed some elements.
      # Pass a default value for last to be used when only one element is present.
      #
      #  format_arg_pair(["foo"], last: {})                       # => ["foo", {}]
      #  format_arg_pair([{ "foo" => :build }], last: {})         # => [{ "foo" => :build }, {}]
      #  format_arg_pair(["foo", { since: :big_sur }], last: {}) # => ["foo", { since: :big_sur }]
      sig {
        type_parameters(:U, :V)
          .params(
            args: T.any([T.type_parameter(:U)], [T.type_parameter(:U), T.type_parameter(:V)]),
            last: T.type_parameter(:V),
          ).returns([T.type_parameter(:U), T.type_parameter(:V)])
      }
      def self.format_arg_pair(args, last:)
        case args
        in [elem]
          [elem, last]
        in [elem1, elem2]
          [elem1, elem2]
        else
          raise ArgumentError, "Expected one or two elements, got #{args.inspect}"
        end
      end
    end
  end
end
