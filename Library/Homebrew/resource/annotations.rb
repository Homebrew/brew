# typed: strict
# frozen_string_literal: true

class Resource
  class BottleManifest
    sig { returns(T::Hash[String, T.untyped]) }
    def tab
      tab = manifest_annotations["sh.brew.tab"]
      raise Error, "Couldn't find tab from manifest." if tab.blank?

      begin
        JSON.parse(tab)
      rescue JSON::ParserError
        raise Error, "Couldn't parse tab JSON."
      end
    end

    sig { returns(T.nilable(Integer)) }
    def bottle_size
      manifest_annotations["sh.brew.bottle.size"]&.to_i
    end

    sig { returns(T.nilable(Integer)) }
    def installed_size
      manifest_annotations["sh.brew.bottle.installed_size"]&.to_i
    end

    sig { returns(T.nilable(T::Array[String])) }
    def path_exec_files
      manifest_annotations["sh.brew.path_exec_files"]&.split(",")
    end

    sig { returns(T.nilable(T::Hash[String, Object])) }
    def sbom_supplement
      supplement = manifest_annotations["sh.brew.sbom.supplement"]
      return if supplement.blank?

      parsed_supplement = JSON.parse(supplement)
      return unless parsed_supplement.is_a?(Hash)

      if (tags = parsed_supplement["tags"]).is_a?(Hash)
        tag_supplement = tags[Utils::Bottles.tag.to_s]
        return tag_supplement if tag_supplement.is_a?(Hash)

        return
      end

      parsed_supplement
    rescue JSON::ParserError
      nil
    end

    # The Sigstore bundle published with the bottle, which only its own manifest holds.
    sig { returns(T.nilable(String)) }
    def attestation_bundle = manifest_annotations[GitHubPackages::ATTESTATION_ANNOTATION]

    private

    sig { returns(T::Hash[String, String]) }
    def manifest_annotations
      cached = @manifest_annotations
      return cached unless cached.nil?

      json = begin
        JSON.parse(cached_manifest)
      rescue JSON::ParserError
        raise Error, "The downloaded GitHub Packages manifest was corrupted or modified (it is not valid JSON): " \
                     "\n#{cached_download}"
      end

      # A bottle's own manifest has layers where an index lists manifests.
      manifests = json.key?("layers") ? [json] : json["manifests"]
      raise Error, "Missing 'manifests' section." if manifests.blank?

      manifests_annotations = manifests.filter_map { |m| m["annotations"] }
      raise Error, "Missing 'annotations' section." if manifests_annotations.blank?

      checksum = bottle.resource.checksum
      raise "Checksum is nil" if checksum.nil?

      bottle_digest = checksum.hexdigest
      bottle_image_ref = image_ref(bottle.tag)
      manifests_annotation = manifests_annotations.find do |m|
        next if m["sh.brew.bottle.digest"] != bottle_digest

        m["org.opencontainers.image.ref.name"] == bottle_image_ref
      end
      raise Error, "Couldn't find manifest matching bottle checksum." if manifests_annotation.blank?

      @manifest_annotations = manifests_annotation.to_h { |key, value| [key.to_s, value.to_s] }
    end
  end
end
