# typed: strict
# frozen_string_literal: true

class SBOM
  sig {
    params(
      supplement:        T.nilable(SPDXHash),
      formula_full_name: String,
      formula_name:      String,
      version:           Version,
      tar_gz_sha256:     String,
      root_url:          String,
      license:           String,
      created_date:      String,
    ).returns(T.nilable(String))
  }
  def self.github_packages_sbom_supplement_annotation(supplement, formula_full_name:, formula_name:, version:,
                                                      tar_gz_sha256:, root_url:, license:, created_date:)
    require "github_packages"

    add_bottle_package_to_supplement(
      supplement,
      bottle_package(
        formula_full_name,
        formula_name,
        version,
        tar_gz_sha256,
        root_url:,
        license:,
        created_date:,
      ),
    )&.to_json
  end

  sig {
    params(
      spdxfile:         Pathname,
      homebrew_version: String,
      time:             Integer,
      supplement:       T.nilable(SPDXHash),
    ).void
  }
  def self.update_pour_metadata(spdxfile, homebrew_version:, time:, supplement: nil)
    return unless spdxfile.exist?

    spdx = JSON.parse(spdxfile.read)
    return unless spdx.is_a?(Hash)

    creation_info = spdx["creationInfo"]
    return unless creation_info.is_a?(Hash)

    creation_info["created"] = Time.at(time).utc.iso8601
    creation_info["creators"] = ["Tool: https://github.com/Homebrew/brew@#{homebrew_version}"]
    merge_spdx_supplement(spdx, supplement) if supplement
    spdxfile.atomic_write(JSON.pretty_generate(spdx))
  rescue JSON::ParserError
    nil
  end

  private

  sig { params(spdx: SPDXHash, supplement: SPDXHash).void }
  def self.merge_spdx_supplement(spdx, supplement)
    ["documentDescribes", "packages", "relationships"].each do |key|
      spdx_value = spdx[key]
      supplement_value = supplement[key]
      next if !spdx_value.is_a?(Array) || !supplement_value.is_a?(Array)

      spdx_value.concat(supplement_value)
    end
  end
  private_class_method :merge_spdx_supplement

  sig {
    params(
      supplement:     T.nilable(SPDXHash),
      bottle_package: SPDXHash,
    ).returns(T.nilable(SPDXHash))
  }
  def self.add_bottle_package_to_supplement(supplement, bottle_package)
    return if supplement.nil?

    if (tags = supplement["tags"]).is_a?(Hash)
      tag_supplements = tags.filter_map do |tag, tag_supplement|
        next if !tag.is_a?(String) || !tag_supplement.is_a?(Hash)

        [tag, add_bottle_package_to_supplement(tag_supplement, bottle_package)]
      end.to_h.compact
      return { "tags" => tag_supplements } if tag_supplements.present?
    end

    packages = supplement["packages"]
    return unless packages.is_a?(Array)

    document_describes = supplement["documentDescribes"]
    relationships = supplement["relationships"]
    # Bottles may be uploaded by a newer brew than the one that built them.
    legacy_bottle_id = "SPDXRef-Bottle-#{bottle_package.fetch("name")}"
    if relationships.is_a?(Array) && relationships.any? do |relationship|
         relationship.is_a?(Hash) && relationship["relatedSpdxElement"] == legacy_bottle_id
       end
      bottle_package = bottle_package.merge("SPDXID" => legacy_bottle_id)
    end
    document_describes += [bottle_package.fetch("SPDXID")] if document_describes.is_a?(Array)
    {
      "documentDescribes" => document_describes.is_a?(Array) ? document_describes : [],
      "packages"          => packages + [bottle_package],
      "relationships"     => relationships.is_a?(Array) ? relationships : [],
    }
  end
  private_class_method :add_bottle_package_to_supplement
end
