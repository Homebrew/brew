# typed: strict
# frozen_string_literal: true

class SBOM
  private

  sig { returns(T::Hash[String, SPDXSymbolHash]) }
  def compiler_packages
    packages = {
      "SPDXRef-Compiler" => {
        SPDXID:           "SPDXRef-Compiler",
        name:             compiler.to_s,
        versionInfo:      assert_value(built_on["xcode"]),
        filesAnalyzed:    false,
        licenseDeclared:  assert_value(nil),
        licenseConcluded: assert_value(nil),
        copyrightText:    assert_value(nil),
        downloadLocation: assert_value(nil),
        checksums:        [],
        externalRefs:     [],
      },
    }

    if stdlib.present?
      packages["SPDXRef-Stdlib"] = {
        SPDXID:           "SPDXRef-Stdlib",
        name:             stdlib.to_s,
        versionInfo:      stdlib.to_s,
        filesAnalyzed:    false,
        licenseDeclared:  assert_value(nil),
        licenseConcluded: assert_value(nil),
        copyrightText:    assert_value(nil),
        downloadLocation: assert_value(nil),
        checksums:        [],
        externalRefs:     [],
      }
    end

    packages
  end

  sig { returns(T::Array[SPDXSymbolHash]) }
  def generate_files_json
    checksum = source.checksum.presence
    return [] unless checksum

    [
      {
        SPDXID:    SBOM.spdx_id("File-#{name}"),
        fileName:  source.url.to_s.split("/").last.presence || "#{name}-#{spec_version}",
        checksums: [
          {
            algorithm:     "SHA256",
            checksumValue: checksum.hexdigest,
          },
        ],
      },
    ]
  end

  sig {
    params(bottling: T::Boolean).returns(T::Array[SPDXSymbolHash])
  }
  def full_spdx_runtime_dependencies(bottling:)
    return [] if bottling || @runtime_dependencies.blank?

    @runtime_dependencies.compact.filter_map do |dependency|
      next if dependency.blank?

      dependency_bottle = dependency["bottle"]
      next unless dependency_bottle.is_a?(Hash)

      bottle_info = get_bottle_info(dependency_bottle)
      next if bottle_info.blank?

      dependency_name = dependency.fetch("name").to_s
      dependency_pkg_version = dependency.fetch("pkg_version").to_s
      dependency_formula_pkg_version = dependency.fetch("formula_pkg_version").to_s

      # Only set bottle URL if the dependency is the same version as the formula/bottle.
      bottle_url = bottle_info["url"] if dependency_pkg_version == dependency_formula_pkg_version

      dependency_json = {
        SPDXID:           SBOM.spdx_id("Package-SPDXRef-#{dependency_name}-#{dependency_pkg_version}"),
        name:             dependency_name,
        versionInfo:      dependency_pkg_version,
        filesAnalyzed:    false,
        licenseDeclared:  assert_value(nil),
        licenseConcluded: assert_value(dependency["license"]),
        downloadLocation: assert_value(bottle_url),
        copyrightText:    assert_value(nil),
        checksums:        [
          {
            algorithm:     "SHA256",
            checksumValue: assert_value(bottle_info["sha256"]),
          },
        ],
        externalRefs:     [
          {
            referenceCategory: "PACKAGE-MANAGER",
            referenceLocator:  SBOM.brew_purl(dependency.fetch("full_name").to_s, dependency_pkg_version),
            referenceType:     "purl",
          },
        ],
      }
      dependency_json
    end
  end

  sig { params(base: T.nilable(T::Hash[String, Object])).returns(T.nilable(T::Hash[String, String])) }
  def get_bottle_info(base)
    return if base.blank?

    files = base["files"]
    return unless files.is_a?(Hash)

    bottle_info = files[Utils::Bottles.tag.to_sym] || files[:all]
    return unless bottle_info.is_a?(Hash)

    bottle_info.to_h { |key, value| [key.to_s, value.to_s] }
  end

  sig { params(bottling: T::Boolean).returns(T::Boolean) }
  def bottle_package?(bottling:)
    !bottling && get_bottle_info(source.bottle).present? && source.spec == :stable && source.version.present?
  end

  sig { params(bottling: T::Boolean).returns(String) }
  def described_package_spdx_id(bottling:)
    if bottle_package?(bottling:)
      bottle_spdx_id
    else
      SBOM.spdx_id("Archive-#{name}-src")
    end
  end

  sig { returns(String) }
  def bottle_spdx_id
    SBOM.spdx_id("Bottle-#{name}")
  end

  sig { returns(Symbol) }
  def compiler
    @compiler.presence&.to_sym || DevelopmentTools.default_compiler
  end

  sig { returns(T.nilable(Tap)) }
  def tap
    tap_name = source.tap_name
    Tap.fetch(tap_name) if tap_name
  end

  sig { returns(T.nilable(Version)) }
  def spec_version
    source.version
  end

  sig { returns(Time) }
  def source_modified_time
    Time.at(@source_modified_time).utc
  end

  sig { params(val: Object).returns(String) }
  def assert_value(val)
    return :NOASSERTION.to_s if val.blank?

    val.to_s
  end
end
