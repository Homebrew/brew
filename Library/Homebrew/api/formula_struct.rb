# typed: strict
# frozen_string_literal: true

require "service"
require "utils/spdx"
require "install_steps"

module Homebrew
  module API
    class FormulaStruct < T::Struct
      sig { params(formula_hash: T::Hash[String, T.anything]).returns(FormulaStruct) }
      def self.from_hash(formula_hash)
        formula_hash = ::Formula.deep_remove_placeholders(formula_hash)
        formula_hash = formula_hash.transform_keys(&:to_sym)
                                   .slice(*decorator.all_props)
                                   .compact_blank
        new(**formula_hash)
      end

      PREDICATES = [
        :bottle,
        :deprecate,
        :disable,
        :head,
        :keg_only,
        :no_autobump,
        :pour_bottle,
        :service,
        :service_run,
        :service_name,
        :stable,
      ].freeze

      SKIP_SERIALIZATION = [
        # Bottle checksums have special serialization done by the serialize_bottle method
        :bottle_checksums,
      ].freeze

      SPECS = [:head, :stable].freeze

      # :any_skip_relocation is the most common in homebrew/core
      DEFAULT_CELLAR = :any_skip_relocation

      DependsOnArgs = T.type_alias do
        T.any(
          # Dependencies
          T.any(
            # Formula name: "foo"
            String,
            # Formula name and dependency types: { "foo" => :build } or { "foo" => [:test, :no_linkage] }
            T::Hash[String, T.any(Symbol, T::Array[Symbol])],
          ),
          # Requirements
          T.any(
            # Requirement name: :macos
            Symbol,
            # Requirement name and other info: { macos: :build }
            T::Hash[Symbol, T::Array[T.anything]],
          ),
        )
      end

      UsesFromMacOSArgs = T.type_alias do
        [
          T.any(
            # Formula name: "foo"
            String,
            # Formula name and dependency type: { "foo" => :build }
            # Formula name, dependency type, and version bounds: { "foo" => :build, since: :big_sur }
            T::Hash[T.any(String, Symbol), T.any(Symbol, T::Array[Symbol])],
          ),
          # If the first argument is only a name, this argument contains the version bounds: { since: :big_sur }
          T::Hash[Symbol, Symbol],
        ]
      end

      SerializedBottle = T.type_alias do
        {
          "bottle_tag"               => T.nilable(Symbol),
          "bottle_cellar"            => T.nilable(T.any(String, Symbol)),
          "bottle_checksum"          => String,
          "bottle_manifest_checksum" => T.nilable(String),
        }
      end

      PREDICATES.each do |predicate_name|
        present_method_name = :"#{predicate_name}_present"
        predicate_method_name = :"#{predicate_name}?"

        const present_method_name, T::Boolean, default: false

        define_method(predicate_method_name) do
          send(present_method_name)
        end
      end

      # Changes to this struct must be mirrored in Homebrew::API::Formula.generate_formula_struct_hash
      const :aliases, T::Array[String], default: []
      const :bottle_checksums, T::Array[T::Hash[Symbol, T.any(String, Symbol)]], default: []
      const :bottle_rebuild, Integer, default: 0
      const :caveats, T.nilable(String)
      const :compatibility_version, T.nilable(Integer)
      const :conflicts, T::Array[[String, T::Hash[Symbol, String]]], default: []
      const :deprecate_args, T::Hash[Symbol, T.nilable(T.any(String, Symbol))], default: {}
      const :desc, String
      const :disable_args, T::Hash[Symbol, T.nilable(T.any(String, Symbol))], default: {}
      const :executables, T::Array[String], default: []
      const :head_dependencies, T::Array[DependsOnArgs], default: []
      const :head_url_args, [String, T::Hash[Symbol, T.anything]], default: ["", {}]
      const :head_uses_from_macos, T::Array[UsesFromMacOSArgs], default: []
      const :homepage, String
      const :incompatible, T::Boolean, default: false
      const :keg_only_args, T::Array[T.any(String, Symbol)], default: []
      const :license, SPDX::LicenseExpression
      const :link_overwrite_paths, T::Array[String], default: []
      const :local_patch_checksums, T::Hash[String, String], default: {}
      const :no_autobump_args, T::Hash[Symbol, T.any(String, Symbol)], default: {}
      const :oldnames, T::Array[String], default: []
      const :post_install_defined, T::Boolean, default: false
      const :post_install_steps, Homebrew::InstallSteps::Steps, default: []
      const :pour_bottle_args, T::Hash[Symbol, Symbol], default: {}
      const :revision, Integer, default: 0
      const :ruby_source_checksum, String
      const :service_args, T::Array[[Symbol, BasicObject]], default: []
      const :service_name_args, T::Hash[Symbol, String], default: {}
      const :service_run_args, T::Array[Homebrew::Service::RunParam], default: []
      const :service_run_kwargs, T::Hash[Symbol, Homebrew::Service::RunParam], default: {}
      const :stable_dependencies, T::Array[DependsOnArgs], default: []
      const :stable_patches, T::Array[T::Hash[T.any(String, Symbol), T.untyped]], default: []
      const :stable_checksum, T.nilable(String)
      const :stable_url_args, [String, T::Hash[Symbol, T.anything]], default: ["", {}]
      const :stable_uses_from_macos, T::Array[UsesFromMacOSArgs], default: []
      const :stable_version, String
      const :version_scheme, Integer, default: 0
      const :versioned_formulae, T::Array[String], default: []

      sig { params(other: T.anything).returns(T::Boolean) }
      def ==(other)
        case other
        when FormulaStruct
          serialize == other.serialize
        else
          false
        end
      end

      sig { params(bottle_tag: ::Utils::Bottles::Tag).returns(T.nilable(SerializedBottle)) }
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

        {
          "bottle_tag"               => tag&.to_sym,
          "bottle_cellar"            => cellar,
          "bottle_checksum"          => bottle_spec.checksum.to_s,
          "bottle_manifest_checksum" => bottle_spec.manifest_checksum&.to_s,
        }
      end

      sig { params(bottle_tag: ::Utils::Bottles::Tag).returns(T::Hash[String, T.anything]) }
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

      sig { params(hash: T::Hash[String, T.anything], bottle_tag: ::Utils::Bottles::Tag).returns(FormulaStruct) }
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
