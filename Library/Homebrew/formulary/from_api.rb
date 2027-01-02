# typed: strict
# frozen_string_literal: true

module Formulary
  # Construct formula classes from API metadata without evaluating Ruby source.
  module FromAPI
    extend T::Helpers

    requires_ancestor { T.class_of(Formulary) }

    sig {
      params(name: String, formula_struct: Homebrew::API::FormulaStruct, api_source: T::Hash[String, T.untyped],
             tap_git_head: String, flags: T::Array[String], internal_api: T::Boolean).returns(T.class_of(Formula))
    }
    def load_formula_from_struct!(name, formula_struct, api_source:, tap_git_head:, flags:, internal_api: false)
      mod = replace_namespace(:"FormulaNamespaceAPI#{namespace_key(api_source.to_json)}")

      mod.const_set(:BUILD_FLAGS, flags)

      ext = formula_struct.source_extension
      ruby_source_path = "Formula/#{CoreTap.instance.new_formula_subdirectory(name)}/#{name.downcase}.#{ext}"

      klass = Class.new(::Formula) do
        @loaded_from_api = T.let(true, T.nilable(T::Boolean))
        @loaded_from_internal_api = T.let(internal_api, T.nilable(T::Boolean))
        @api_source = T.let(api_source, T.nilable(T::Hash[String, T.untyped]))

        if ext == "jsonc"
          deny_network_access!
          source_path = CoreTap.instance.path/ruby_source_path
          define_method(:path) { source_path }
          define_method(:tap_path) { source_path }
        end
        desc formula_struct.desc
        homepage formula_struct.homepage
        license formula_struct.license
        revision formula_struct.revision
        version_scheme formula_struct.version_scheme
        compatibility_version formula_struct.compatibility_version

        FromAPI.apply_specs(self, formula_struct)

        keg_only(*formula_struct.keg_only_args) if formula_struct.keg_only?

        deprecate!(**formula_struct.deprecate_args) if formula_struct.deprecate?
        disable!(**formula_struct.disable_args) if formula_struct.disable?

        formula_struct.conflicts.each { |name, args| conflicts_with(name, **args) }

        formula_struct.link_overwrite_paths.each { |path| link_overwrite path }

        @post_install_steps = T.let(formula_struct.post_install_steps, T.nilable(Homebrew::InstallSteps::Steps))
        @post_install_steps_defined = T.let(@post_install_steps.present?, T.nilable(T::Boolean))

        define_method(:install) do
          raise NotImplementedError, "Cannot build from source from abstract formula."
        end

        define_method(:post_install_defined?) { formula_struct.post_install_defined }

        if formula_struct.service?
          service do
            run(*formula_struct.service_run_args, **formula_struct.service_run_kwargs) if formula_struct.service_run?
            name(**formula_struct.service_name_args) if formula_struct.service_name?

            formula_struct.service_args.each { |key, arg| public_send(key, arg) }
          end
        end

        define_method(:caveats) { formula_struct.caveats }
        define_method(:tap_git_head) { tap_git_head }
        define_method(:oldnames) { formula_struct.oldnames }
        define_method(:aliases) { formula_struct.aliases }
        define_method(:versioned_formulae_names) { formula_struct.versioned_formulae }
        define_method(:ruby_source_path) { ruby_source_path }
        define_method(:ruby_source_checksum) do
          checksum = formula_struct.ruby_source_checksum
          Checksum.new(checksum) if checksum
        end
        define_method(:local_patch_checksums) { formula_struct.local_patch_checksums }
      end

      mod.const_set(class_s(name), klass)

      api_cache = (platform_cache[:api] ||= {})
      api_cache[name] = klass
    end

    # Apply source and bottle specifications from the API to the new formula class.
    sig { params(klass: T.class_of(Formula), formula_struct: Homebrew::API::FormulaStruct).void }
    def self.apply_specs(klass, formula_struct)
      if formula_struct.stable?
        apply_stable_spec(klass, formula_struct)
      end

      if formula_struct.head?
        klass.head do
          url(*formula_struct.head_url_args)

          formula_struct.head_dependencies.each { |dep| depends_on dep }

          formula_struct.head_uses_from_macos.each { |args| uses_from_macos(*args) }
        end
      end

      klass.no_autobump!(**formula_struct.no_autobump_args) if formula_struct.no_autobump?

      if formula_struct.bottle?
        klass.bottle do
          root_url Homebrew::EnvConfig.bottle_domain
          rebuild formula_struct.bottle_rebuild
          formula_struct.bottle_checksums.each { |args| sha256(**args) }
        end
      end

      klass.pour_bottle?(**formula_struct.pour_bottle_args) if formula_struct.pour_bottle?
    end

    sig { params(klass: T.class_of(Formula), formula_struct: Homebrew::API::FormulaStruct).void }
    private_class_method def self.apply_stable_spec(klass, formula_struct)
      klass.stable do
        url(*formula_struct.stable_url_args)
        version formula_struct.stable_version
        formula_struct.stable_checksum&.then { sha256 it }

        formula_struct.stable_patches.each do |patch_hash|
          patch patch_hash.fetch("strip").to_sym do
            T.bind(self, Resource::Patch)

            if (patch_url = patch_hash["url"])
              url patch_url
              patch_sha256 = patch_hash["sha256"]
              sha256 patch_sha256 if patch_sha256
              patch_apply = patch_hash["apply"]
              apply patch_apply if patch_apply
              patch_directory = patch_hash["directory"]
              directory patch_directory if patch_directory
            elsif (patch_file = patch_hash["file"])
              file patch_file
            end

            if (patch_resolves = patch_hash["resolves"])
              resolves(*patch_resolves.map { |resolved| resolved.fetch("id") })
            end
          end
        end

        formula_struct.stable_dependencies.each { |dep| depends_on dep }

        formula_struct.stable_uses_from_macos.each { |args| uses_from_macos(*args) }
      end
    end
  end
end
