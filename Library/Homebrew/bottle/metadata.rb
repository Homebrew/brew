# typed: strict
# frozen_string_literal: true

class Bottle
  sig { returns(T::Hash[String, T.untyped]) }
  def tab_attributes
    resource = github_packages_manifest_resource
    return {} unless resource&.downloaded?

    begin
      resource.tab
    rescue Resource::BottleManifest::Error, ChecksumMismatchError
      fetch_tab(quiet: true)
      resource.tab
    end
  end

  sig { returns(T.nilable(Integer)) }
  def bottle_size
    resource = github_packages_manifest_resource
    return unless resource&.downloaded?

    resource.bottle_size
  end

  sig { returns(T.nilable(Integer)) }
  def installed_size
    resource = github_packages_manifest_resource
    return unless resource&.downloaded?

    resource.installed_size
  end

  sig { returns(T.nilable(T::Array[String])) }
  def path_exec_files
    resource = github_packages_manifest_resource
    return unless resource&.downloaded?

    resource.path_exec_files
  end

  sig { returns(T.nilable(T::Hash[String, Object])) }
  def sbom_supplement
    resource = github_packages_manifest_resource
    return unless resource&.downloaded_and_valid?

    resource.sbom_supplement
  end

  private

  sig { returns(T::Boolean) }
  def custom_bottle_domain?
    Homebrew::EnvConfig.bottle_domain_custom? && root_url == Homebrew::EnvConfig.bottle_domain
  end

  sig {
    params(manifest_sha256: T.nilable(String), media_type: String, listed_by_index: T::Boolean)
      .returns(Resource::BottleManifest)
  }
  def manifest_resource(manifest_sha256, media_type, listed_by_index: false)
    resource = Resource::BottleManifest.new(self)
    # `brew cleanup` keeps only the downloads their name links to, so the
    # manifest an index lists must not take the index's name.
    resource.name = "#{resource.name}--#{tag}" if listed_by_index

    resource_version = @resource.version
    odie "resource version is nil" if resource_version.nil?

    version_rebuild = GitHubPackages.version_rebuild(resource_version, rebuild)
    resource.version(version_rebuild)

    image_name = GitHubPackages.image_formula_name(@name)
    # A digest names one immutable manifest; a tag can be moved to another.
    manifest_reference = if manifest_sha256
      "sha256:#{manifest_sha256}"
    else
      GitHubPackages.image_version_rebuild(version_rebuild)
    end
    manifest_path = "#{image_name}/manifests/#{manifest_reference}"
    resource.sha256(manifest_sha256) if manifest_sha256
    resource.url(
      "#{root_url}/#{manifest_path}",
      using:   CurlGitHubPackagesDownloadStrategy,
      headers: ["Accept: #{media_type}"],
    )
    # Give a legacy mirror the first chance to serve the manifest. Many
    # contain only bottle archives, so retain GHCR as a fallback. By
    # contrast, `$HOMEBREW_ARTIFACT_DOMAIN` must provide an OCI registry
    # proxy for bottle blobs and manifests; the strategy rewrites the GHCR
    # URL for it.
    resource.mirror("#{HOMEBREW_BOTTLE_DEFAULT_DOMAIN}/#{manifest_path}") if custom_bottle_domain?
    T.cast(resource.downloader, CurlGitHubPackagesDownloadStrategy).resolved_basename =
      "#{name}-#{version_rebuild}.bottle_manifest.json"
    resource
  end

  sig { returns(T::Boolean) }
  def compatible_locations_from_tab?
    tab = tab_attributes
    @spec.compatible_locations?(tag: @tag, built_prefix: tab["built_prefix"],
                                padded_prefix: tab["padded_prefix"] == true)
  end

  sig { params(val: T.nilable(String), specs: T::Hash[Symbol, T.anything]).returns(T.nilable(String)) }
  def root_url(val = nil, specs = {})
    return @root_url if val.nil?

    @root_url = T.let(val, T.nilable(String))

    filename = self.filename
    resource_checksum = resource.checksum
    odie "resource checksum is nil" if resource_checksum.nil?

    path, resolved_basename = Utils::Bottles.path_resolved_basename(val, name, resource_checksum, filename)
    specs[:using] ||= DownloadStrategyDetector.detect(val)
    specs[:bottle] = true
    @resource.url("#{val}/#{path}", **specs)
    return if resolved_basename.blank?

    downloader = @resource.downloader
    return unless downloader.is_a?(CurlGitHubPackagesDownloadStrategy)

    downloader.resolved_basename = resolved_basename
  end
end
