# typed: strict
# frozen_string_literal: true

require "package_json"

module Formulary
  # A platform-specific snapshot of a stable keg. It cannot build or test a formula.
  module InstalledJSON
    JSONData = Homebrew::PackageJSON
    private_constant :JSONData

    sig { params(formula: Formula).returns(String) }
    def self.generate(formula)
      if formula.head? || formula.post_install_defined?
        raise ArgumentError, "Cannot store HEAD or Ruby post-install hooks"
      end

      requirements = formula.serialized_requirements.filter_map do |requirement|
        requirement.merge("specs" => [:stable]) if requirement.fetch("specs").include?(:stable)
      end
      data = {
        "installed_formula"     => 1,
        "name"                  => formula.name,
        "version"               => formula.version.to_s,
        "revision"              => formula.revision,
        "version_scheme"        => formula.version_scheme,
        "compatibility_version" => formula.compatibility_version,
        "url"                   => formula.active_spec.url,
        "sha256"                => formula.active_spec.checksum&.to_s,
        "desc"                  => formula.desc,
        "homepage"              => formula.homepage,
        "license"               => SPDX.license_expression_to_string(formula.license),
        "keg_only_reason"       => formula.keg_only_reason&.to_hash,
        "preserve_rpath"        => formula.preserve_rpath?,
        "dependencies"          => formula.dependencies_hash.except("head_dependencies").compact_blank,
        "requirements"          => requirements,
        "link_overwrite"        => formula.class.link_overwrite_paths.to_a,
        "conflicts"             => formula.conflicts.to_h { |c| [c.name, c.reason] },
        "caveats"               => formula.caveats_with_placeholders,
        "service"               => (formula.service.to_hash if formula.service?),
        "post_install_steps"    => formula.post_install_steps,
      }.compact_blank
      data = data.deep_transform_values do |value|
        next value if !value.is_a?(String) && !value.is_a?(Pathname)

        value.to_s
             .gsub(HOMEBREW_CELLAR.to_s, HOMEBREW_CELLAR_PLACEHOLDER)
             .gsub(HOMEBREW_PREFIX.to_s, HOMEBREW_PREFIX_PLACEHOLDER)
             .gsub(Dir.home, HOMEBREW_HOME_PLACEHOLDER)
      end
      JSON.pretty_generate(data) << "\n"
    end

    sig { params(data: JSONData::Data, path: Pathname, flags: T::Array[String]).returns(T.class_of(Formula)) }
    def self.load(data, path:, flags:)
      JSONData.object(data, keys: %w[
        installed_formula name version revision version_scheme compatibility_version url sha256 desc homepage license
        keg_only_reason preserve_rpath dependencies requirements link_overwrite conflicts
        caveats service post_install_steps
      ])
      raise ArgumentError, "Unsupported installed formula format" unless data.fetch("installed_formula").eql?(1)
      raise ArgumentError, "Installed formula name must match the filename" if data.fetch("name") != path.stem

      data = Formula.deep_remove_placeholders(data)
      klass = Class.new(Formula)
      # Formula.inherited runs before this anonymous class can read its namespace's BUILD_FLAGS.
      klass.initialize_software_specs(flags) if flags.present?
      klass.deny_network_access!
      klass.preserve_rpath if data.fetch("preserve_rpath", false) == true
      klass.url JSONData.string(data.fetch("url"), "url")
      klass.version JSONData.string(data.fetch("version"), "version")
      klass.revision JSONData.integer(data.fetch("revision", 0), "revision")
      klass.version_scheme JSONData.integer(data.fetch("version_scheme", 0), "version_scheme")
      if (compatibility = data["compatibility_version"])
        klass.compatibility_version JSONData.integer(compatibility, "compatibility_version")
      end
      klass.sha256 JSONData.checksum(data["sha256"]) if data.key?("sha256")
      klass.desc JSONData.string(data["desc"], "desc") if data.key?("desc")
      klass.homepage JSONData.string(data["homepage"], "homepage") if data.key?("homepage")
      if data.key?("license")
        klass.license SPDX.string_to_license_expression(JSONData.string(data["license"], "license"))
      end

      apply_metadata(klass, data)
      klass.define_method(:install) { raise NotImplementedError, "Cannot build from installed metadata" }
      klass
    rescue KeyError, TypeError, NoMethodError => e
      raise ArgumentError, e.message
    end

    sig { params(klass: T.class_of(Formula), data: JSONData::Data).void }
    private_class_method def self.apply_metadata(klass, data)
      require "api/formula"

      dependencies = data.fetch("dependencies", {})
      requirements = data.fetch("requirements", [])
      raise ArgumentError, "Invalid installed dependencies" unless dependencies.is_a?(Hash)
      raise ArgumentError, "Invalid installed requirements" unless requirements.is_a?(Array)

      deps, uses = Homebrew::API::Formula::FormulaStructGenerator.process_dependencies_and_requirements(
        dependencies, requirements, :stable
      )
      deps.each { |dep| klass.depends_on dep }
      uses.each { |args| klass.uses_from_macos(*args) }
      if (keg_only = data["keg_only_reason"])
        reason = JSONData.object(keg_only, keys: %w[reason explanation])
        value = JSONData.string(reason.fetch("reason"), "reason")
        explanation = JSONData.string(reason.fetch("explanation"), "explanation", blank: true)
        klass.keg_only Utils.convert_to_string_or_symbol(value), explanation
      end
      JSONData.strings(data.fetch("link_overwrite", []), "link_overwrite").each { |path| klass.link_overwrite path }
      conflicts = data.fetch("conflicts", {})
      raise ArgumentError, "Invalid installed conflicts" unless conflicts.is_a?(Hash)

      conflicts.each { |name, reason| klass.conflicts_with(name, because: reason) }
      if data.key?("caveats")
        caveats = JSONData.string(data["caveats"], "caveats")
        klass.define_method(:caveats) { caveats }
      end
      apply_service(klass, data["service"]) if data["service"]
      if (steps = data["post_install_steps"])
        raise ArgumentError, "Invalid installed post-install steps" unless steps.is_a?(Array)

        klass.post_install_steps(*steps)
      end
    end

    sig { params(klass: T.class_of(Formula), service: Object).void }
    private_class_method def self.apply_service(klass, service)
      raise ArgumentError, "Invalid installed service" unless service.is_a?(Hash)

      # Only dispatch keys produced by the service DSL's explicit decoder.
      settings = Homebrew::Service.from_hash(service)
      klass.service do
        settings.each do |key, value|
          if [:run, :name].include?(key) && value.is_a?(Hash)
            public_send(key, **value)
          else
            public_send(key, value)
          end
        end
      end
    end
  end
end
