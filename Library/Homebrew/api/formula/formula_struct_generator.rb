# typed: strict
# frozen_string_literal: true

require "autobump"
require "deprecate_disable"
require "api/formula/dependencies"
require "api/formula/requirements"

module Homebrew
  module API
    module Formula
      # Methods for generating FormulaStruct instances from API data.
      module FormulaStructGenerator
        module_function

        sig { params(hash: T::Hash[String, T.untyped], bottle_tag: Utils::Bottles::Tag).returns(FormulaStruct) }
        def generate_formula_struct_hash(hash, bottle_tag: Homebrew::SimulateSystem.current_tag)
          hash = Homebrew::API.merge_variations(hash, bottle_tag:).dup.deep_stringify_keys

          hash["bottle_checksums"] = begin
            files = hash.dig("bottle", "stable", "files") || {}
            files.map do |tag, bottle_spec|
              {
                cellar:          Utils.convert_to_string_or_symbol(bottle_spec.fetch("cellar")),
                manifest_sha256: bottle_spec["manifest_sha256"],
                tag.to_sym => bottle_spec.fetch("sha256"),
              }.compact
            end
          end

          hash["bottle_rebuild"] = hash.dig("bottle", "stable", "rebuild")

          conflicts_with = hash["conflicts_with"] || []
          hash["conflicts"] = conflicts_with.zip(hash["conflicts_with_reasons"] || []).map do |name, reason|
            [name, reason.present? ? { because: reason } : {}]
          end

          %w[deprecate_args disable_args].each do |key|
            next unless (args = hash[key])

            args = args.transform_keys(&:to_sym)
            args[:because] = DeprecateDisable.to_reason_string_or_symbol(args[:because], type: :formula)
            hash[key] = args
          end

          hash["head_url_args"] = begin
            # Fall back to "" to satisfy the type checker. If the head URL is missing, head_present will be false.
            url = hash.dig("urls", "head", "url") || ""
            specs = {
              branch: hash.dig("urls", "head", "branch"),
              using:  hash.dig("urls", "head", "using")&.to_sym,
            }.compact_blank
            [url, specs]
          end

          if (keg_only_hash = hash["keg_only_reason"])
            reason = Utils.convert_to_string_or_symbol(keg_only_hash.fetch("reason"))
            hash["keg_only_args"] = [reason, keg_only_hash["explanation"]].compact
          end

          hash["license"] = SPDX.string_to_license_expression(hash["license"])

          hash["link_overwrite_paths"] = hash["link_overwrite"]

          if (reason = hash["no_autobump_message"])
            hash["no_autobump_args"] = { because: Autobump.reason_from_api(reason) }
          end

          if (condition = hash["pour_bottle_only_if"])
            hash["pour_bottle_args"] = { only_if: condition.to_sym }
          end

          hash["ruby_source_checksum"] = hash.dig("ruby_source_checksum", "sha256")

          if (service_hash = hash["service"])
            service_hash = Homebrew::Service.from_hash(service_hash)

            hash["service_run_args"], hash["service_run_kwargs"] = case (run = service_hash[:run])
            when Hash
              [[], run]
            when Array, String
              [[run], {}]
            else
              [[], {}]
            end

            hash["service_name_args"] = service_hash[:name]

            hash["service_args"] = service_hash.filter_map do |key, arg|
              [key.to_sym, arg] if key != :name && key != :run
            end
          end

          hash["stable_checksum"] = hash.dig("urls", "stable", "checksum")

          hash["stable_url_args"] = begin
            url = hash.dig("urls", "stable", "url")
            specs = {
              tag:      hash.dig("urls", "stable", "tag"),
              revision: hash.dig("urls", "stable", "revision"),
              using:    hash.dig("urls", "stable", "using")&.to_sym,
            }.compact_blank
            [url, specs]
          end

          hash["stable_version"] = hash.dig("versions", "stable")

          # Do dependency processing last because it's more involved and depends on other fields
          hash["requirements_array"] = hash["requirements"]

          stable_dependency_hash = {
            "dependencies"             => hash["dependencies"] || [],
            "build_dependencies"       => hash["build_dependencies"] || [],
            "test_dependencies"        => hash["test_dependencies"] || [],
            "recommended_dependencies" => hash["recommended_dependencies"] || [],
            "optional_dependencies"    => hash["optional_dependencies"] || [],
            "no_linkage_dependencies"  => hash["no_linkage_dependencies"] || [],
            "uses_from_macos"          => hash["uses_from_macos"] || [],
            "uses_from_macos_bounds"   => hash["uses_from_macos_bounds"] || [],
          }

          stable_dependencies, stable_uses_from_macos = process_dependencies_and_requirements(
            stable_dependency_hash,
            hash["requirements_array"],
            :stable,
          )

          # hash["head_dependencies"] is always present unless the stable and head deps are identical
          head_dependency_hash = hash["head_dependencies"] || stable_dependency_hash
          head_dependencies, head_uses_from_macos = process_dependencies_and_requirements(
            head_dependency_hash,
            hash["requirements_array"],
            :head,
          )

          hash["stable_dependencies"] = stable_dependencies
          hash["stable_patches"] = hash["patches"] || []
          hash["stable_uses_from_macos"] = stable_uses_from_macos
          hash["head_dependencies"] = head_dependencies
          hash["head_uses_from_macos"] = head_uses_from_macos

          # Should match FormulaStruct::PREDICATES
          hash["bottle_present"] = hash["bottle"].present?
          hash["deprecate_present"] = hash["deprecate_args"].present?
          hash["disable_present"] = hash["disable_args"].present?
          hash["head_present"] = hash.dig("urls", "head").present?
          hash["keg_only_present"] = hash["keg_only_reason"].present?
          hash["no_autobump_present"] = hash["no_autobump_message"].present?
          hash["pour_bottle_present"] = hash["pour_bottle_only_if"].present?
          hash["service_present"] = hash["service"].present?
          hash["service_run_present"] = hash.dig("service", "run").present?
          hash["service_name_present"] = hash.dig("service", "name").present?
          hash["stable_present"] = hash.dig("urls", "stable").present?

          active_spec = hash["stable_present"] ? :stable : :head
          hash["incompatible"] = process_requirements(hash["requirements_array"] || [], active_spec).any? do |args|
            requirement = DependencyCollector.new.build(args)
            requirement.required? && !requirement.platform_supported?(bottle_tag)
          end

          FormulaStruct.from_hash(hash)
        end
      end
    end
  end
end
