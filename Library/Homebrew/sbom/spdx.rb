# typed: strict
# frozen_string_literal: true

class SBOM
  sig {
    params(
      formula_full_name: String,
      formula_name:      String,
      version:           Version,
      tar_gz_sha256:     String,
      root_url:          String,
      license:           String,
      created_date:      String,
    ).returns(SPDXHash)
  }
  def self.bottle_package(formula_full_name, formula_name, version, tar_gz_sha256, root_url:, license:, created_date:)
    {
      "SPDXID"           => spdx_id("Bottle-#{formula_name}"),
      "name"             => formula_name,
      "versionInfo"      => version.to_s,
      "filesAnalyzed"    => false,
      "licenseDeclared"  => "NOASSERTION",
      "builtDate"        => created_date,
      "licenseConcluded" => license.presence || "NOASSERTION",
      "downloadLocation" => "#{root_url}/#{GitHubPackages.image_formula_name(formula_name)}/" \
                            "blobs/sha256:#{tar_gz_sha256}",
      "copyrightText"    => "NOASSERTION",
      "externalRefs"     => [
        {
          "referenceCategory" => "PACKAGE-MANAGER",
          "referenceLocator"  => brew_purl(formula_full_name, version),
          "referenceType"     => "purl",
        },
      ],
      "checksums"        => [
        {
          "algorithm"     => "SHA256",
          "checksumValue" => tar_gz_sha256,
        },
      ],
    }
  end
  private_class_method :bottle_package

  # Returns an SPDX identifier, escaping punctuation and the dot escape delimiter.
  sig { params(id: String).returns(String) }
  def self.spdx_id(id)
    escaped_id = id.gsub(/[^a-zA-Z0-9-]/) { |character| ".#{character.unpack1("H*")}." }
    "SPDXRef-#{escaped_id}"
  end

  sig { params(full_name: String, version: T.nilable(T.any(String, Version))).returns(String) }
  def self.brew_purl(full_name, version)
    namespace, _, name = full_name.rpartition("/")
    Homebrew::Vulns::Purl.new(
      type:      "brew",
      namespace: namespace.presence,
      name:,
      version:   version&.to_s,
    ).to_s
  end

  sig { params(bottling: T::Boolean).returns(T::Hash[Symbol, T.anything]) }
  def to_spdx_sbom(bottling: false)
    runtime_full = full_spdx_runtime_dependencies(bottling:)
    compiler_info = compiler_packages
    compiler_info = {} if bottling

    bottle = []
    if bottle_package?(bottling:) &&
       (bottle_info = get_bottle_info(source.bottle)) &&
       (stable_version = source.version)
      bottle << {
        SPDXID:           bottle_spdx_id,
        name:             name.to_s,
        versionInfo:      stable_version.to_s,
        filesAnalyzed:    false,
        licenseDeclared:  assert_value(nil),
        builtDate:        source_modified_time.iso8601,
        licenseConcluded: assert_value(license),
        downloadLocation: bottle_info.fetch("url"),
        copyrightText:    assert_value(nil),
        externalRefs:     [
          {
            referenceCategory: "PACKAGE-MANAGER",
            referenceLocator:  SBOM.brew_purl([source.tap_name, name].compact.join("/"), stable_version),
            referenceType:     "purl",
          },
        ],
        checksums:        [
          {
            algorithm:     "SHA256",
            checksumValue: bottle_info.fetch("sha256"),
          },
        ],
      }
    end

    patches = source.patches.each_with_index.filter_map do |patch, index|
      next unless patch.is_a?(ExternalPatch)

      package = {
        SPDXID:           SBOM.spdx_id("Patch-#{name}-#{index}"),
        name:             "#{name} patch #{index}",
        filesAnalyzed:    false,
        licenseDeclared:  assert_value(nil),
        licenseConcluded: assert_value(nil),
        downloadLocation: assert_value(patch.url),
        copyrightText:    assert_value(nil),
        checksums:        [],
        externalRefs:     [],
      }
      if (checksum = patch.resource.checksum.presence)
        package[:checksums] = [
          {
            algorithm:     "SHA256",
            checksumValue: checksum.hexdigest,
          },
        ]
      end
      package
    end

    source_purl = SBOM.brew_purl([source.tap_name, name].compact.join("/"), spec_version)

    external_refs = T.let([
      {
        referenceCategory: "PACKAGE-MANAGER",
        referenceLocator:  source_purl,
        referenceType:     "purl",
      },
    ], T::Array[SPDXSymbolHash])

    if (registry_pkg = Homebrew::Vulns::Identify.registry_package(source.url))
      external_refs << {
        referenceCategory: "PACKAGE-MANAGER",
        referenceLocator:  registry_pkg.purl,
        referenceType:     "purl",
      }
    end

    packages = [
      {
        SPDXID:           SBOM.spdx_id("Archive-#{name}-src"),
        name:             name.to_s,
        versionInfo:      spec_version.to_s,
        filesAnalyzed:    false,
        licenseDeclared:  assert_value(nil),
        builtDate:        source_modified_time.iso8601,
        licenseConcluded: assert_value(license),
        downloadLocation: source.url,
        copyrightText:    assert_value(nil),
        externalRefs:     external_refs,
        checksums:        source.checksum.presence&.then do |checksum|
          [{ algorithm: "SHA256", checksumValue: checksum.hexdigest }]
        end || [],
      },
    ] + patches + runtime_full + compiler_info.values + bottle
    files = generate_files_json

    runtime_relations = runtime_full.map do |dependency|
      {
        spdxElementId:      dependency[:SPDXID],
        relationshipType:   "RUNTIME_DEPENDENCY_OF",
        relatedSpdxElement: described_package_spdx_id(bottling:),
      }
    end

    patch_relations = source.patches.each_with_index.filter_map do |patch, index|
      next unless patch.is_a?(ExternalPatch)

      {
        spdxElementId:      SBOM.spdx_id("Patch-#{name}-#{index}"),
        relationshipType:   "PATCH_APPLIED",
        relatedSpdxElement: SBOM.spdx_id("Archive-#{name}-src"),
      }
    end

    base_relations = T.let([], T::Array[SPDXSymbolHash])

    if source.checksum.present?
      base_relations << {
        spdxElementId:      SBOM.spdx_id("File-#{name}"),
        relationshipType:   "PACKAGE_OF",
        relatedSpdxElement: SBOM.spdx_id("Archive-#{name}-src"),
      }
    end

    unless bottling
      base_relations << {
        spdxElementId:      "SPDXRef-Compiler",
        relationshipType:   "BUILD_TOOL_OF",
        relatedSpdxElement: SBOM.spdx_id("Archive-#{name}-src"),
      }

      if compiler_info["SPDXRef-Stdlib"].present?
        base_relations << {
          spdxElementId:      "SPDXRef-Stdlib",
          relationshipType:   "DEPENDENCY_OF",
          relatedSpdxElement: described_package_spdx_id(bottling:),
        }
      end
    end

    {
      SPDXID:            "SPDXRef-DOCUMENT",
      spdxVersion:       "SPDX-2.3",
      name:              "SBOM-SPDX-#{name}-#{spec_version}",
      creationInfo:      {
        created:  source_modified_time.iso8601,
        creators: ["Tool: https://github.com/Homebrew/brew"],
      },
      dataLicense:       "CC0-1.0",
      documentNamespace: "https://formulae.brew.sh/spdx/#{name}-#{spec_version}.json",
      documentDescribes: packages.map { |dependency| dependency[:SPDXID] },
      files:,
      packages:,
      relationships:     runtime_relations + patch_relations + base_relations,
    }
  end

  sig { returns(SPDXHash) }
  def to_spdx_supplement
    runtime_full = full_spdx_runtime_dependencies(bottling: false)
    compiler_info = compiler_packages
    packages = runtime_full + compiler_info.values
    relationships = T.let([], T::Array[SPDXSymbolHash])
    runtime_full.each do |dependency|
      relationships << {
        spdxElementId:      dependency[:SPDXID],
        relationshipType:   "RUNTIME_DEPENDENCY_OF",
        relatedSpdxElement: bottle_spdx_id,
      }
    end

    if compiler_info["SPDXRef-Compiler"].present?
      relationships << {
        spdxElementId:      "SPDXRef-Compiler",
        relationshipType:   "BUILD_TOOL_OF",
        relatedSpdxElement: SBOM.spdx_id("Archive-#{name}-src"),
      }
    end

    if compiler_info["SPDXRef-Stdlib"].present?
      relationships << {
        spdxElementId:      "SPDXRef-Stdlib",
        relationshipType:   "DEPENDENCY_OF",
        relatedSpdxElement: bottle_spdx_id,
      }
    end

    {
      "documentDescribes" => packages.map { |package| package[:SPDXID] },
      "packages"          => packages,
      "relationships"     => relationships,
    }
  end
end
