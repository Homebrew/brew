# typed: strict
# frozen_string_literal: true

class GitHubPackages
  sig {
    params(
      user: String, token: String, skopeo: Pathname, formula_full_name: String,
      bottle_hash: T::Hash[String, T.untyped], keep_old: T::Boolean, dry_run: T::Boolean, warn_on_error: T::Boolean,
      attestation_bundles: T.nilable(T::Array[String]),
      already_uploaded: T.nilable(T.proc.params(index_sha256: String).void)
    ).returns(T.nilable(Image))
  }
  def build_image(user, token, skopeo, formula_full_name, bottle_hash, keep_old:, dry_run:, warn_on_error:,
                  attestation_bundles:, &already_uploaded)
    result = preupload_check(user, token, skopeo, formula_full_name, bottle_hash,
                             keep_old:, dry_run:, warn_on_error:, &already_uploaded)
    # Skip upload if preupload check returned early.
    return if result.nil?

    formula_name, org, repo, version, rebuild, version_rebuild, image_name, image_uri, base_index = *result

    root, blobs = prepare_image_layout(formula_full_name, version_rebuild)

    formula, bottle = bottle_hash.fetch_values("formula", "bottle")
    git_path, git_revision, remote = formula.values_at("tap_git_path", "tap_git_revision", "tap_git_remote")

    source_org_repo = "#{org}/#{repo}"
    revision = git_revision.presence || "HEAD"
    source = "https://github.com/#{source_org_repo}/blob/#{revision}/#{git_path}"

    formula_core_tap = formula_full_name.exclude?("/")
    documentation = documentation_url(formula_name, remote, formula_core_tap:)

    license = formula["license"].to_s
    created_date = bottle["date"]
    if base_index
      image_index = JSON.parse(base_index)
      formula_annotations_hash, manifests = image_index.fetch_values("annotations", "manifests")
    else
      require "utils/spdx"
      image_license = SPDX.truncate_license(license)

      formula_annotations_hash = {
        "com.github.package.type"                => GITHUB_PACKAGE_TYPE,
        "org.opencontainers.image.created"       => created_date,
        "org.opencontainers.image.description"   => formula["desc"],
        "org.opencontainers.image.documentation" => documentation,
        "org.opencontainers.image.licenses"      => image_license,
        "org.opencontainers.image.ref.name"      => version_rebuild,
        "org.opencontainers.image.revision"      => git_revision,
        "org.opencontainers.image.source"        => source,
        "org.opencontainers.image.title"         => formula_full_name,
        "org.opencontainers.image.url"           => formula["homepage"],
        "org.opencontainers.image.vendor"        => org,
        "org.opencontainers.image.version"       => version.to_s, # Schema accepts strings for version
      }.compact_blank
      manifests = []
    end

    processed_image_refs = manifests.to_set do |manifest|
      manifest["annotations"]["org.opencontainers.image.ref.name"]
    end

    require "sbom"

    pkg_version, source_repo = attestation_metadata(formula, remote, source_org_repo, attestation_bundles,
                                                    formula_core_tap:)
    new_manifests = bottle["tags"].map do |bottle_tag, tag_hash|
      bottle_tag = Utils::Bottles::Tag.from_symbol(bottle_tag.to_sym)
      all_bottle = bottle_tag.to_sym == :all

      tag = GitHubPackages.version_rebuild(version, rebuild, bottle_tag.to_s)

      unless processed_image_refs.add?(tag)
        puts
        odie "A bottle JSON for #{bottle_tag} is present, but it is already in the image index!"
      end

      local_file = tag_hash["local_filename"]
      odebug "Uploading #{local_file}"

      tar_gz_sha256 = Digest::SHA256.file(local_file).hexdigest
      FileUtils.ln local_file, blobs/tar_gz_sha256, force: true

      if attestation_bundles && pkg_version
        filename = Bottle::Filename.new(formula_name, pkg_version, bottle_tag, rebuild)
        attestation = verify_attestation(attestation_bundles, tar_gz_sha256, filename, local_file, source_repo)
      end

      tab = tag_hash["tab"]
      platform_hash, glibc_version, cpu_variant = bottle_platform(bottle_tag, tab)

      config_json_sha256, config_json_size = write_image_config(blobs, platform_hash, local_file)
      descriptor_annotations_hash = {
        "org.opencontainers.image.ref.name" => tag,
        "sh.brew.bottle.cpu.variant"        => cpu_variant,
        "sh.brew.bottle.digest"             => tar_gz_sha256,
        "sh.brew.bottle.glibc.version"      => glibc_version,
        "sh.brew.bottle.size"               => File.size(local_file).to_s,
        "sh.brew.bottle.installed_size"     => tag_hash["installed_size"].to_s,
        "sh.brew.license"                   => license,
        "sh.brew.tab"                       => (all_bottle ? tab.except("arch", "built_on") : tab).to_json,
        "sh.brew.sbom.supplement"           => SBOM.github_packages_sbom_supplement_annotation(
          tag_hash["sbom"], formula_full_name:, formula_name:, version:, tar_gz_sha256:,
          root_url: bottle["root_url"], license:, created_date:
        ),
        "sh.brew.path_exec_files"           => tag_hash["path_exec_files"]&.join(","),
      }.compact_blank

      # TODO: upload/add tag_hash["all_files"] somewhere.

      annotations_hash = formula_annotations_hash.merge(descriptor_annotations_hash).merge({
        "org.opencontainers.image.created"       => created_date,
        "org.opencontainers.image.documentation" => documentation,
        "org.opencontainers.image.title"         => "#{formula_full_name} #{tag}",
        # Not in `descriptor_annotations_hash`, which the image index repeats for every bottle.
        ATTESTATION_ANNOTATION                   => attestation,
      }).compact_blank.sort.to_h

      manifest_json_sha256, manifest_json_size = write_image_manifest(
        blobs, local_file, tar_gz_sha256, annotations_hash, config_json_sha256:, config_json_size:
      )

      {
        mediaType:   MANIFEST_MEDIA_TYPE,
        digest:      "sha256:#{manifest_json_sha256}",
        size:        manifest_json_size,
        platform:    all_bottle ? nil : platform_hash,
        annotations: descriptor_annotations_hash,
      }.compact
    end

    index_json_sha256 = write_image_index(root, blobs, version_rebuild, formula_annotations_hash,
                                          manifests:, new_manifests:, include_manifests: !base_index.nil?)

    package_name = "#{GitHubPackages.repo_without_prefix(repo)}/#{image_name}"
    base_index_sha256 = Digest::SHA256.hexdigest(base_index) if base_index
    Image.new(root:, uri: image_uri, index_sha256: index_json_sha256, base_index_sha256:,
              new_manifest_digests: new_manifests.map { |manifest| manifest.fetch(:digest) },
              package_url: "https://github.com/orgs/#{org}/packages/container/package/#{package_name}")
  end

  private

  sig {
    params(formula: T::Hash[String, T.untyped], remote: Object, source_org_repo: String,
           attestation_bundles: T.nilable(T::Array[String]), formula_core_tap: T::Boolean)
      .returns([T.nilable(PkgVersion), T.nilable(String)])
  }
  def attestation_metadata(formula, remote, source_org_repo, attestation_bundles, formula_core_tap:)
    pkg_version = PkgVersion.parse(formula["pkg_version"]) if attestation_bundles
    source_repo = if attestation_bundles && !formula_core_tap
      require "attestation"
      remote.to_s[Homebrew::Attestation::GITHUB_REPOSITORY_REGEX, 1] || source_org_repo
    end
    [pkg_version, source_repo]
  end

  sig {
    params(formula_name: String, remote: T.nilable(String), formula_core_tap: T::Boolean)
      .returns(T.nilable(String))
  }
  def documentation_url(formula_name, remote, formula_core_tap:)
    if formula_core_tap
      "https://formulae.brew.sh/formula/#{formula_name}"
    elsif remote&.start_with?("https://github.com/")
      remote
    end
  end

  sig {
    params(root: Pathname, blobs: Pathname, version_rebuild: String, annotations: T::Hash[String, Object],
           manifests: T::Array[T::Hash[String, Object]], new_manifests: T::Array[T::Hash[Symbol, Object]],
           include_manifests: T::Boolean).returns(String)
  }
  def write_image_index(root, blobs, version_rebuild, annotations, manifests:, new_manifests:, include_manifests:)
    image_index = {
      schemaVersion: 2,
      manifests:     manifests + new_manifests,
      annotations:,
    }
    validate_schema!(IMAGE_INDEX_SCHEMA_URI, image_index)
    index_json_sha256, index_json_size = write_hash(blobs, image_index)
    raise "Image index too large!" if index_json_size >= MANIFEST_SIZE_LIMIT

    index_json = {
      schemaVersion: 2,
      manifests:     [{
        mediaType:   INDEX_MEDIA_TYPE,
        digest:      "sha256:#{index_json_sha256}",
        size:        index_json_size,
        annotations: { "org.opencontainers.image.ref.name" => version_rebuild },
      }],
    }
    index_json[:manifests].concat(new_manifests) if include_manifests
    validate_schema!(IMAGE_INDEX_SCHEMA_URI, index_json)
    write_hash(root, index_json, "index.json")
    index_json_sha256
  end

  sig {
    params(blobs: Pathname, local_file: String, tar_gz_sha256: String, annotations_hash: T::Hash[String, Object],
           config_json_sha256: String, config_json_size: Integer).returns([String, Integer])
  }
  def write_image_manifest(blobs, local_file, tar_gz_sha256, annotations_hash, config_json_sha256:, config_json_size:)
    image_manifest = {
      schemaVersion: 2,
      config:        {
        mediaType: "application/vnd.oci.image.config.v1+json",
        digest:    "sha256:#{config_json_sha256}",
        size:      config_json_size,
      },
      layers:        [{
        mediaType:   "application/vnd.oci.image.layer.v1.tar+gzip",
        digest:      "sha256:#{tar_gz_sha256}",
        size:        File.size(local_file),
        annotations: {
          "org.opencontainers.image.title" => local_file,
        },
      }],
      annotations:   annotations_hash,
    }
    validate_schema!(IMAGE_MANIFEST_SCHEMA_URI, image_manifest)
    manifest_json_sha256, manifest_json_size = write_hash(blobs, image_manifest)
    raise "Image manifest too large!" if manifest_json_size >= MANIFEST_SIZE_LIMIT

    [manifest_json_sha256, manifest_json_size]
  end

  sig { params(formula_full_name: String, version_rebuild: String).returns([Pathname, Pathname]) }
  def prepare_image_layout(formula_full_name, version_rebuild)
    # Formulae in different taps can share a name and version.
    root = Pathname("#{formula_full_name}--#{version_rebuild}")
    FileUtils.rm_rf root
    root.mkpath

    image_layout = { imageLayoutVersion: "1.0.0" }
    validate_schema!(IMAGE_LAYOUT_SCHEMA_URI, image_layout)
    write_hash(root, image_layout, "oci-layout")

    blobs = root/"blobs/sha256"
    blobs.mkpath
    [root, blobs]
  end
end
