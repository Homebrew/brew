# typed: strict
# frozen_string_literal: true

require "utils/executable"

require "utils/curl"
require "utils/gzip"
require "utils/output"
require "json"
require "zlib"
require "extend/hash/keys"
require "system_command"

# GitHub Packages client.
class GitHubPackages
  include Context
  include SystemCommand::Mixin
  include Utils::Output::Mixin

  URL_DOMAIN = "ghcr.io"
  URL_PREFIX = T.let("https://#{URL_DOMAIN}/v2/".freeze, String)
  DOCKER_PREFIX = T.let("docker://#{URL_DOMAIN}/".freeze, String)
  public_constant :URL_DOMAIN
  private_constant :URL_PREFIX
  private_constant :DOCKER_PREFIX

  class Downloads < T::Struct
    const :source, String
    const :all_time, Integer
    const :last_30_days, Integer
    const :start_date, String
    const :end_date, String
    const :fetched_at, String
  end

  # GitHub's package overview includes exact totals and daily chart values.
  # Cache successful snapshots per UTC day for CLI and API generation callers.
  sig { params(formula_name: String).returns(T.nilable(Downloads)) }
  def self.downloads(formula_name)
    cache = HOMEBREW_CACHE/"github-packages-downloads/#{formula_name}.json"
    if cache.exist?
      begin
        cached = Downloads.from_hash(JSON.parse(cache.read))
        return cached if cached.fetched_at.start_with?(Time.now.utc.strftime("%F"))
      rescue JSON::ParserError, TypeError, ArgumentError
        nil
      end
    end

    escaped_name = image_formula_name(formula_name).gsub("/", "%2F")
    url = "https://github.com/Homebrew/homebrew-core/pkgs/container/core%2F#{escaped_name}"
    output = Utils::Curl.curl_output("--fail", "--compressed", url)
    return unless output.success?

    total = output.stdout[%r{Total downloads</span>\s*<h3[^>]*title="(\d+)"}, 1]
    chart = output.stdout[%r{aria-label="Downloads for the last 30 days">.*?</svg>}m]
    return if total.nil? || chart.nil?

    bars = chart.scan(/<rect\b[^>]*>/m).flatten
    daily = bars.filter_map do |bar|
      date = bar[/\bdata-date="(\d{4}-\d{2}-\d{2})"/, 1]
      count = bar[/\bdata-merge-count="(\d+)"/, 1]
      next if date.nil? || count.nil?

      [date, count.to_i]
    end.to_h
    return if daily.empty? || daily.length != bars.length

    dates = daily.keys.sort
    downloads = Downloads.new(source: url, all_time: total.to_i, last_30_days: daily.values.sum,
                              start_date: dates.fetch(0), end_date: dates.fetch(-1), fetched_at: Time.now.utc.iso8601)
    cache.dirname.mkpath
    cache.atomic_write(JSON.generate(downloads.serialize))
    downloads
  end

  URL_REGEX = %r{(?:#{Regexp.escape(URL_PREFIX)}|#{Regexp.escape(DOCKER_PREFIX)})([\w-]+)/([\w-]+)}

  # Valid OCI tag characters
  # https://github.com/opencontainers/distribution-spec/blob/main/spec.md#workflow-categories
  VALID_OCI_TAG_REGEX = /^[a-zA-Z0-9_][a-zA-Z0-9._-]{0,127}$/

  # Translate Homebrew tab.arch to OCI platform.architecture
  TAB_ARCH_TO_PLATFORM_ARCHITECTURE = T.let(
    {
      "arm64"  => "arm64",
      "x86_64" => "amd64",
    }.freeze,
    T::Hash[String, String],
  )

  # Translate Homebrew built_on.os to OCI platform.os
  BUILT_ON_OS_TO_PLATFORM_OS = T.let(
    {
      "Linux"     => "linux",
      "Macintosh" => "darwin",
    }.freeze,
    T::Hash[String, String],
  )

  INDEX_MEDIA_TYPE = "application/vnd.oci.image.index.v1+json"
  MANIFEST_MEDIA_TYPE = "application/vnd.oci.image.manifest.v1+json"
  # Holds a bottle's Sigstore bundle as JSON, in the bottle's own manifest only.
  ATTESTATION_ANNOTATION = "sh.brew.attestation"

  # GitHub Packages returns an error 500 for a larger manifest.
  manifest_size_limit = 4 * 1024 * 1024
  MANIFEST_SIZE_LIMIT = T.let(manifest_size_limit.freeze, Integer)
  # GitHub Packages can serve the index a tag had, or an error, for a moment after a push.
  PUSHED_TAG_READS = 5
  private_constant :MANIFEST_SIZE_LIMIT, :PUSHED_TAG_READS

  # An image built from a formula's bottles, ready to upload.
  class Image < T::Struct
    const :root, Pathname
    const :uri, String
    const :package_url, String
    const :index_sha256, String
    # The image index on GitHub Packages when this image was built, which `--keep-old` adds to.
    const :base_index_sha256, T.nilable(String)
    const :new_manifest_digests, T::Array[String], factory: -> { [] }
  end

  # Builds every image before uploading any. The block is given the SHA-256 of
  # each image index by formula name, which is what a bottle block's
  # `manifest_sha256` pins, so they can be committed before they are uploaded.
  # It is also given that of each image that is already uploaded, so was not built,
  # if it lists every bottle in `bottles_hash`.
  #
  # Given `attestation_bundles`, each a Sigstore bundle as JSON, every bottle
  # built into an image must have one that verifies as it would on install.
  # It is published as the `sh.brew.attestation` annotation of the bottle's
  # own manifest.
  sig {
    params(
      bottles_hash:        T::Hash[String, T.untyped],
      keep_old:            T::Boolean,
      dry_run:             T::Boolean,
      warn_on_error:       T::Boolean,
      attestation_bundles: T.nilable(T::Array[String]),
      _block:              T.nilable(
        T.proc.params(manifest_sha256s: T::Hash[String, String], uploaded_sha256s: T::Hash[String, String]).void,
      ),
    ).void
  }
  def upload_bottles(bottles_hash, keep_old:, dry_run:, warn_on_error:, attestation_bundles: nil, &_block)
    user = Homebrew::EnvConfig.github_packages_user
    token = Homebrew::EnvConfig.github_packages_token

    raise UsageError, "HOMEBREW_GITHUB_PACKAGES_USER is unset." if user.blank?
    raise UsageError, "HOMEBREW_GITHUB_PACKAGES_TOKEN is unset." if token.blank?

    skopeo = Utils::Executable.ensure!("skopeo", reason: "upload")

    require "json_schemer"

    load_schemas!

    # First, check and build them all so that we won't encounter an error in
    # the middle of uploading bottles.
    uploaded_sha256s = T.let({}, T::Hash[String, String])
    images = bottles_hash.to_h do |formula_full_name, bottle_hash|
      [formula_full_name,
       build_image(user, token, skopeo, formula_full_name, bottle_hash, keep_old:, dry_run:, warn_on_error:,
                   attestation_bundles:) { |index_sha256| uploaded_sha256s[formula_full_name] = index_sha256 }]
    end.compact

    yield images.transform_values(&:index_sha256), uploaded_sha256s if block_given?

    bottle_count = bottles_hash.count
    bottles_hash.each_with_index do |(formula_full_name, bottle_hash), index|
      # We run the preupload check again to prevent TOCTOU bugs. A bottle block may now
      # pin this image, so failing this check is an error and never only a warning.
      if (image = images[formula_full_name])
        if image.base_index_sha256
          # Publish the new manifests by digest before changing the shared tag.
          repository = image.uri.rpartition(":").first
          image.new_manifest_digests.each.with_index(1) do |digest, position|
            copy_image(user, token, skopeo, "oci:#{image.root}:@#{position}", "#{repository}@#{digest}",
                       multi_arch: "all", dry_run:)
          end
        end

        result = preupload_check(user, token, skopeo, formula_full_name, bottle_hash,
                                 keep_old:, dry_run:, warn_on_error: false)
        if result
          current_index = result.last
          current_digest = Digest::SHA256.hexdigest(current_index) if current_index
          odie "#{image.uri} changed while its image was being built!" if current_digest != image.base_index_sha256

          upload_image(user, token, skopeo, image, dry_run:)
        end
      end
      next if bottle_count < 3

      uploaded_count = index + 1
      remaining = bottle_count - uploaded_count
      ohai "Upload progress: #{uploaded_count} formula(e) uploaded, #{remaining} remaining"
    end
  end

  sig { params(version: Version, rebuild: Integer, bottle_tag: T.nilable(String)).returns(String) }
  def self.version_rebuild(version, rebuild, bottle_tag = nil)
    bottle_tag = (".#{bottle_tag}" if bottle_tag.present?)

    rebuild = if rebuild.positive?
      if bottle_tag
        ".#{rebuild}"
      else
        "-#{rebuild}"
      end
    end

    "#{version}#{bottle_tag}#{rebuild}"
  end

  sig { params(repo: String).returns(String) }
  def self.repo_without_prefix(repo)
    # Remove redundant repository prefix for a shorter name.
    repo.delete_prefix("homebrew-")
  end

  sig { params(org: String, repo: String, prefix: String).returns(String) }
  def self.root_url(org, repo, prefix = URL_PREFIX)
    # `docker`/`skopeo` insist on lowercase organisation (“repository name”).
    org = org.downcase

    "#{prefix}#{org}/#{repo_without_prefix(repo)}"
  end

  sig { params(url: T.nilable(String)).returns(T.nilable(String)) }
  def self.root_url_if_match(url)
    return if url.blank?

    _, org, repo, = *url.to_s.match(URL_REGEX)
    return if org.blank? || repo.blank?

    root_url(org, repo)
  end

  sig { params(formula_name: String).returns(String) }
  def self.image_formula_name(formula_name)
    # Invalid docker name characters:
    # - `/` makes sense because we already use it to separate repository/formula.
    # - `x` makes sense because we already use it in `Formulary`.
    formula_name.tr("@", "/")
                .tr("+", "x")
  end

  sig { params(version_rebuild: String).returns(String) }
  def self.image_version_rebuild(version_rebuild)
    unless version_rebuild.match?(VALID_OCI_TAG_REGEX)
      raise ArgumentError, "GitHub Packages versions must match #{VALID_OCI_TAG_REGEX.source}!"
    end

    version_rebuild
  end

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

    # Formulae in different taps can share a name and version.
    root = Pathname("#{formula_full_name}--#{version_rebuild}")
    FileUtils.rm_rf root
    root.mkpath

    image_layout = { imageLayoutVersion: "1.0.0" }
    validate_schema!(IMAGE_LAYOUT_SCHEMA_URI, image_layout)
    write_hash(root, image_layout, "oci-layout")

    blobs = root/"blobs/sha256"
    blobs.mkpath

    git_path = bottle_hash["formula"]["tap_git_path"]
    git_revision = bottle_hash["formula"]["tap_git_revision"]

    source_org_repo = "#{org}/#{repo}"
    revision = git_revision.presence || "HEAD"
    source = "https://github.com/#{source_org_repo}/blob/#{revision}/#{git_path}"

    formula_core_tap = formula_full_name.exclude?("/")
    documentation = if formula_core_tap
      "https://formulae.brew.sh/formula/#{formula_name}"
    elsif (remote = bottle_hash["formula"]["tap_git_remote"]) && remote.start_with?("https://github.com/")
      remote
    end

    license = bottle_hash["formula"]["license"].to_s
    created_date = bottle_hash["bottle"]["date"]
    if base_index
      image_index = JSON.parse(base_index)
      formula_annotations_hash = image_index.fetch("annotations")
      manifests = image_index.fetch("manifests")
    else
      require "utils/spdx"
      image_license = SPDX.truncate_license(license)

      formula_annotations_hash = {
        "com.github.package.type"                => GITHUB_PACKAGE_TYPE,
        "org.opencontainers.image.created"       => created_date,
        "org.opencontainers.image.description"   => bottle_hash["formula"]["desc"],
        "org.opencontainers.image.documentation" => documentation,
        "org.opencontainers.image.licenses"      => image_license,
        "org.opencontainers.image.ref.name"      => version_rebuild,
        "org.opencontainers.image.revision"      => git_revision,
        "org.opencontainers.image.source"        => source,
        "org.opencontainers.image.title"         => formula_full_name,
        "org.opencontainers.image.url"           => bottle_hash["formula"]["homepage"],
        "org.opencontainers.image.vendor"        => org,
        "org.opencontainers.image.version"       => version.to_s, # Schema accepts strings for version
      }.compact_blank
      manifests = []
    end

    processed_image_refs = Set.new
    manifests.each do |manifest|
      processed_image_refs << manifest["annotations"]["org.opencontainers.image.ref.name"]
    end

    require "sbom"

    new_manifests = bottle_hash["bottle"]["tags"].map do |bottle_tag, tag_hash|
      bottle_tag = Utils::Bottles::Tag.from_symbol(bottle_tag.to_sym)
      all_bottle = bottle_tag.to_sym == :all

      tag = GitHubPackages.version_rebuild(version, rebuild, bottle_tag.to_s)

      if processed_image_refs.include?(tag)
        puts
        odie "A bottle JSON for #{bottle_tag} is present, but it is already in the image index!"
      else
        processed_image_refs << tag
      end

      local_file = tag_hash["local_filename"]
      odebug "Uploading #{local_file}"

      tar_gz_sha256 = Digest::SHA256.file(local_file).hexdigest
      FileUtils.ln local_file, blobs/tar_gz_sha256, force: true

      attestation = if attestation_bundles
        require "attestation"

        puts "Verifying the attestation bundle for #{local_file}"
        begin
          Homebrew::Attestation.verify_bottle_bundles(
            attestation_bundles, tar_gz_sha256,
            Bottle::Filename.new(formula_name, PkgVersion.parse(bottle_hash["formula"]["pkg_version"]),
                                 bottle_tag, rebuild),
            # Homebrew/core is the only tap with a trust policy.
            formula_core_tap ? Homebrew::Attestation::HOMEBREW_CORE_REPO : source_org_repo
          ).first
        rescue Homebrew::Attestation::InvalidAttestationError => e
          odie "#{local_file} has no valid attestation bundle!\n#{e.message}"
        end
      end

      tab = tag_hash["tab"]
      architecture = TAB_ARCH_TO_PLATFORM_ARCHITECTURE[tab["arch"].presence || bottle_tag.standardized_arch.to_s]
      raise TypeError, "unknown tab['arch']: #{tab["arch"]}" if architecture.blank?

      os = if tab["built_on"].present? && tab["built_on"]["os"].present?
        BUILT_ON_OS_TO_PLATFORM_OS[tab["built_on"]["os"]]
      elsif bottle_tag.linux?
        "linux"
      else
        "darwin"
      end
      raise TypeError, "unknown tab['built_on']['os']: #{tab.dig("built_on", "os")}" if os.blank?

      os_version = tab["built_on"]["os_version"].presence if tab["built_on"].present?
      case os
      when "darwin"
        os_version ||= "macOS #{bottle_tag.to_macos_version}"
      when "linux"
        os_version&.delete_suffix!(" LTS")
        os_version ||= OS::LINUX_CI_OS_VERSION
        glibc_version = tab["built_on"]["glibc_version"].presence if tab["built_on"].present?
        glibc_version ||= OS::LINUX_GLIBC_CI_VERSION
        cpu_variant = tab.dig("built_on", "oldest_cpu_family") || Hardware::CPU::INTEL_64BIT_OLDEST_CPU.to_s
      end

      platform_hash = {
        architecture:,
        os:,
        "os.version" => os_version,
      }.compact_blank

      tar_sha256 = Digest::SHA256.new
      Zlib::GzipReader.open(local_file) do |gz|
        while (data = gz.read(Utils::Gzip::GZIP_BUFFER_SIZE))
          tar_sha256 << data
        end
      end

      image_config = platform_hash.merge({
        rootfs: {
          type:     "layers",
          diff_ids: ["sha256:#{tar_sha256.hexdigest}"],
        },
      })
      validate_schema!(IMAGE_CONFIG_SCHEMA_URI, image_config)
      config_json_sha256, config_json_size = write_hash(blobs, image_config)

      documentation = "https://formulae.brew.sh/formula/#{formula_name}" if formula_core_tap

      local_file_size = File.size(local_file)

      path_exec_files_string = if (path_exec_files = tag_hash["path_exec_files"].presence)
        path_exec_files.join(",")
      end
      sbom_supplement_annotation = SBOM.github_packages_sbom_supplement_annotation(
        tag_hash["sbom"],
        formula_full_name:,
        formula_name:,
        version:,
        tar_gz_sha256:,
        root_url:          bottle_hash["bottle"]["root_url"],
        license:,
        created_date:,
      )

      descriptor_annotations_hash = {
        "org.opencontainers.image.ref.name" => tag,
        "sh.brew.bottle.cpu.variant"        => cpu_variant,
        "sh.brew.bottle.digest"             => tar_gz_sha256,
        "sh.brew.bottle.glibc.version"      => glibc_version,
        "sh.brew.bottle.size"               => local_file_size.to_s,
        "sh.brew.bottle.installed_size"     => tag_hash["installed_size"].to_s,
        "sh.brew.license"                   => license,
        "sh.brew.tab"                       => (all_bottle ? tab.except("arch", "built_on") : tab).to_json,
        "sh.brew.sbom.supplement"           => sbom_supplement_annotation,
        "sh.brew.path_exec_files"           => path_exec_files_string,
      }.compact_blank

      # TODO: upload/add tag_hash["all_files"] somewhere.

      annotations_hash = formula_annotations_hash.merge(descriptor_annotations_hash).merge(
        {
          "org.opencontainers.image.created"       => created_date,
          "org.opencontainers.image.documentation" => documentation,
          "org.opencontainers.image.title"         => "#{formula_full_name} #{tag}",
          # Not in `descriptor_annotations_hash`, which the image index repeats for every bottle.
          ATTESTATION_ANNOTATION                   => attestation,
        },
      ).compact_blank.sort.to_h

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

      {
        mediaType:   MANIFEST_MEDIA_TYPE,
        digest:      "sha256:#{manifest_json_sha256}",
        size:        manifest_json_size,
        platform:    all_bottle ? nil : platform_hash,
        annotations: descriptor_annotations_hash,
      }.compact
    end

    image_index = {
      schemaVersion: 2,
      manifests:     manifests + new_manifests,
      annotations:   formula_annotations_hash,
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
    index_json[:manifests].concat(new_manifests) if base_index
    validate_schema!(IMAGE_INDEX_SCHEMA_URI, index_json)
    write_hash(root, index_json, "index.json")

    package_name = "#{GitHubPackages.repo_without_prefix(repo)}/#{image_name}"
    base_index_sha256 = Digest::SHA256.hexdigest(base_index) if base_index
    Image.new(root:, uri: image_uri, index_sha256: index_json_sha256, base_index_sha256:,
              new_manifest_digests: new_manifests.map { |manifest| manifest.fetch(:digest) },
              package_url: "https://github.com/orgs/#{org}/packages/container/package/#{package_name}")
  end

  sig { params(user: String, token: String, skopeo: Pathname, image: Image, dry_run: T::Boolean).void }
  def upload_image(user, token, skopeo, image, dry_run:)
    source = "oci:#{image.root}"
    source += ":@0" if image.base_index_sha256
    copy_image(user, token, skopeo, source, image.uri, multi_arch: image.base_index_sha256 ? "index-only" : "all",
                                                       dry_run:)
    ohai "Uploaded to #{image.package_url}" unless dry_run
  end

  sig {
    params(user: String, token: String, skopeo: Pathname, source: String, destination: String,
           multi_arch: String, dry_run: T::Boolean).void
  }
  def copy_image(user, token, skopeo, source, destination, multi_arch:, dry_run:)
    puts
    args = ["copy", "--retry-times=3", "--format=oci", "--multi-arch=#{multi_arch}", "--preserve-digests",
            source, destination]
    if dry_run
      puts "#{skopeo} #{args.join(" ")} --dest-creds=#{user}:$HOMEBREW_GITHUB_PACKAGES_TOKEN"
    else
      args << "--dest-creds=#{user}:#{token}"
      retry_count = 0
      begin
        system_command!(skopeo, verbose: true, print_stdout: true, args:)
      rescue ErrorDuringExecution
        retry_count += 1
        odie "Cannot perform an upload to registry after retrying multiple times!" if retry_count >= 10
        Utils.exponential_backoff_sleep(retry_count)
        retry
      end
    end
  end

  # The `Authorization` header to read an image's manifests with and, unless
  # this is a dry run, to push them with.
  sig { params(image: String, dry_run: T::Boolean).returns(String) }
  def authorization(image, dry_run:)
    return HOMEBREW_GITHUB_PACKAGES_AUTH if dry_run

    user = Homebrew::EnvConfig.github_packages_user
    token = Homebrew::EnvConfig.github_packages_token
    raise UsageError, "HOMEBREW_GITHUB_PACKAGES_USER is unset." if user.blank?
    raise UsageError, "HOMEBREW_GITHUB_PACKAGES_TOKEN is unset." if token.blank?

    # `curl` is given an `Authorization` header on standard input, not as an argument.
    credentials = "Authorization: Basic #{["#{user}:#{token}"].pack("m0")}"
    response = Utils::Curl.curl(
      "--header", credentials,
      "https://#{URL_DOMAIN}/token?service=#{URL_DOMAIN}&scope=repository:#{image}:pull,push",
      secrets: [credentials], print_stdout: false
    )
    token = JSON.parse(response.stdout).fetch("token")
    "Bearer #{token}"
  end

  # A manifest as GitHub Packages serves it. Reading one downloads no bottle.
  sig { params(authorization: String, image: String, reference: String, media_type: String).returns(String) }
  def manifest(authorization, image, reference, media_type)
    manifest = Utils::Curl.curl("--location", "--header", "Authorization: #{authorization}",
                                "--header", "Accept: #{media_type}", "#{URL_PREFIX}#{image}/manifests/#{reference}",
                                secrets: [authorization], print_stdout: false).stdout
    if reference.start_with?("sha256:") && reference != "sha256:#{Digest::SHA256.hexdigest(manifest)}"
      raise "#{image}@#{reference} does not match its digest!"
    end

    manifest
  end

  # Publishes attestation bundles for bottles that are already uploaded, without
  # downloading or uploading a bottle. Each bottle gets a new manifest that only
  # adds its bundle and the image tag gets a new index that only lists those
  # manifests in place of the ones they replace.
  #
  # `index` is the image index the bottle block pins and `manifests` the
  # manifests it lists, by SHA-256. `bundles` has the valid bundles of each to
  # replace, the one to publish first.
  #
  # @return the SHA-256 of the new image index, for the bottle block to pin
  sig {
    params(image: String, tag: String, index: String, manifests: T::Hash[String, String],
           bundles: T::Hash[String, T::Array[String]], dry_run: T::Boolean).returns(String)
  }
  def add_attestations(image, tag, index, manifests, bundles, dry_run:)
    directory = Pathname(Dir.mktmpdir("attestations-", HOMEBREW_TEMP))
    image_index = JSON.parse(index)
    # Written back as it was published, the index changes below in its new manifests' digests and sizes alone.
    if JSON.pretty_generate(image_index) != index
      raise "#{image}:#{tag} image index cannot be rewritten byte for byte!"
    end

    authorization = self.authorization(image, dry_run:)
    tagged_index = manifest(authorization, image, tag, INDEX_MEDIA_TYPE)
    # The index with only the manifests the tag already lists, of an earlier run that stopped before it was pinned.
    resumed_index = JSON.parse(index)
    uploads = image_index.fetch("manifests").zip(resumed_index.fetch("manifests")).filter_map do |descriptor, resumed|
      sha256 = descriptor.fetch("digest").delete_prefix("sha256:")
      next unless (valid_bundles = bundles[sha256])

      replacements = valid_bundles.map do |bundle|
        image_manifest = JSON.parse(published = manifests.fetch(sha256))
        annotations = image_manifest.fetch("annotations").merge(ATTESTATION_ANNOTATION => bundle).sort.to_h
        # Without its bundle the new manifest is the published one, byte for byte.
        unchanged = image_manifest.merge("annotations" => annotations.except(ATTESTATION_ANNOTATION))
        if JSON.pretty_generate(unchanged) != published
          raise "#{image}@sha256:#{sha256} would change in more than its attestation bundle!"
        end

        write_hash(directory, image_manifest.merge("annotations" => annotations))
      end
      # An earlier run that stopped before its bottle block was pinned may have published
      # another of the bundles, which a later listing no longer puts first.
      published = replacements.find { |replacement, _| tagged_index.include?("sha256:#{replacement}") }
      new_sha256, size = published || replacements.fetch(0)
      raise "Image manifest too large!" if size >= MANIFEST_SIZE_LIMIT

      [descriptor, (resumed if published)].each { |d| d&.merge!("digest" => "sha256:#{new_sha256}", "size" => size) }
      ["sha256:#{new_sha256}", MANIFEST_MEDIA_TYPE, directory/new_sha256]
    end
    index_sha256, index_size = write_hash(directory, image_index)
    raise "Image index too large!" if index_size >= MANIFEST_SIZE_LIMIT

    tagged_sha256 = Digest::SHA256.hexdigest(tagged_index)
    # An earlier run published this index and stopped before its bottle block was pinned.
    return index_sha256 if tagged_sha256 == index_sha256
    # e.g. `--keep-old` added bottles to the index and their bottle block is not yet merged.
    if tagged_index != JSON.pretty_generate(resumed_index)
      raise "#{image}:#{tag} is no longer the image index its bottle block pins!"
    end

    # The index goes last, so that it never lists a manifest GitHub Packages does not have.
    [*uploads, [tag, INDEX_MEDIA_TYPE, directory/index_sha256]].each do |reference, media_type, path|
      url = "#{URL_PREFIX}#{image}/manifests/#{reference}"
      if dry_run
        puts "curl --request PUT --header 'Content-Type: #{media_type}' --data-binary @#{path} #{url}"
      else
        Utils::Curl.curl("--request", "PUT", "--header", "Authorization: #{authorization}",
                         "--header", "Content-Type: #{media_type}", "--data-binary", "@#{path}", url,
                         secrets: [authorization], print_stdout: false)
      end
    end
    unless dry_run
      reads = 0
      begin
        if Digest::SHA256.hexdigest(manifest(authorization, image, tag, INDEX_MEDIA_TYPE)) != index_sha256
          raise "#{image}:#{tag} is not the image index that was pushed!"
        end
      rescue RuntimeError
        raise if (reads += 1) >= PUSHED_TAG_READS

        Utils.exponential_backoff_sleep(reads)
        retry
      end
    end

    index_sha256
  ensure
    FileUtils.rm_rf directory if directory && !dry_run
  end

  private

  IMAGE_CONFIG_SCHEMA_URI = "https://opencontainers.org/schema/image/config"
  IMAGE_INDEX_SCHEMA_URI = "https://opencontainers.org/schema/image/index"
  IMAGE_LAYOUT_SCHEMA_URI = "https://opencontainers.org/schema/image/layout"
  IMAGE_MANIFEST_SCHEMA_URI = "https://opencontainers.org/schema/image/manifest"

  GITHUB_PACKAGE_TYPE = "homebrew_bottle"
  private_constant :IMAGE_CONFIG_SCHEMA_URI, :IMAGE_INDEX_SCHEMA_URI, :IMAGE_LAYOUT_SCHEMA_URI,
                   :IMAGE_MANIFEST_SCHEMA_URI, :GITHUB_PACKAGE_TYPE

  sig { void }
  def load_schemas!
    schema_uri("content-descriptor",
               "https://opencontainers.org/schema/image/content-descriptor.json")
    schema_uri("defs", %w[
      https://opencontainers.org/schema/defs.json
      https://opencontainers.org/schema/descriptor/defs.json
      https://opencontainers.org/schema/image/defs.json
      https://opencontainers.org/schema/image/descriptor/defs.json
      https://opencontainers.org/schema/image/index/defs.json
      https://opencontainers.org/schema/image/manifest/defs.json
    ])
    schema_uri("defs-descriptor", %w[
      https://opencontainers.org/schema/descriptor.json
      https://opencontainers.org/schema/defs-descriptor.json
      https://opencontainers.org/schema/descriptor/defs-descriptor.json
      https://opencontainers.org/schema/image/defs-descriptor.json
      https://opencontainers.org/schema/image/descriptor/defs-descriptor.json
      https://opencontainers.org/schema/image/index/defs-descriptor.json
      https://opencontainers.org/schema/image/manifest/defs-descriptor.json
      https://opencontainers.org/schema/index/defs-descriptor.json
    ])
    schema_uri("config-schema", IMAGE_CONFIG_SCHEMA_URI)
    schema_uri("image-index-schema", IMAGE_INDEX_SCHEMA_URI)
    schema_uri("image-layout-schema", IMAGE_LAYOUT_SCHEMA_URI)
    schema_uri("image-manifest-schema", IMAGE_MANIFEST_SCHEMA_URI)
  end

  sig { params(basename: String, uris: T.any(String, T::Array[String])).void }
  def schema_uri(basename, uris)
    # The current `main` version has an invalid JSON schema.
    # Going forward, this should probably be pinned to tags.
    # We currently use features newer than the last one (v1.0.2).
    url = "https://raw.githubusercontent.com/opencontainers/image-spec/170393e57ed656f7f81c3070bfa8c3346eaa0a5a/schema/#{basename}.json"
    out = Utils::Curl.curl_output(url).stdout
    json = JSON.parse(out)

    @schema_json ||= T.let({}, T.nilable(T::Hash[String, T::Hash[String, T.untyped]]))
    Array(uris).each do |uri|
      @schema_json[uri] = json
    end
  end

  T::Sig::WithoutRuntime.sig { params(uri: URI::Generic).returns(T.nilable(T::Hash[String, T.untyped])) }
  def schema_resolver(uri)
    @schema_json&.fetch(uri.to_s.gsub(/#.*/, ""))
  end

  sig { params(schema_uri: String, json: T::Hash[T.any(String, Symbol), T.untyped]).void }
  def validate_schema!(schema_uri, json)
    schema = JSONSchemer.schema(@schema_json&.fetch(schema_uri), ref_resolver: method(:schema_resolver))
    json = json.deep_stringify_keys
    return if schema.valid?(json)

    puts
    ofail "#{Formatter.url(schema_uri)} JSON schema validation failed!"
    oh1 "Errors"
    puts schema.validate(json).to_a.inspect
    oh1 "JSON"
    puts json.inspect
    exit 1
  end

  # The block is given the SHA-256 of the image index of an image whose upload is skipped as it is already uploaded.
  sig {
    params(
      user: String, token: String, skopeo: Pathname, _formula_full_name: String,
      bottle_hash: T::Hash[String, T.untyped], keep_old: T::Boolean, dry_run: T::Boolean, warn_on_error: T::Boolean,
      _already_uploaded: T.nilable(T.proc.params(index_sha256: String).void)
    ).returns(
      T.nilable([String, String, String, Version, Integer, String, String, String, T.nilable(String)]),
    )
  }
  def preupload_check(user, token, skopeo, _formula_full_name, bottle_hash, keep_old:, dry_run:, warn_on_error:,
                      &_already_uploaded)
    formula_name = bottle_hash["formula"]["name"]

    _, org, repo, = *bottle_hash["bottle"]["root_url"].match(URL_REGEX)
    repo = "homebrew-#{repo}" unless repo.start_with?("homebrew-")

    version = Version.new(bottle_hash["formula"]["pkg_version"])
    rebuild = bottle_hash["bottle"]["rebuild"].to_i
    version_rebuild = GitHubPackages.version_rebuild(version, rebuild)

    image_name = GitHubPackages.image_formula_name(formula_name)
    image_tag = GitHubPackages.image_version_rebuild(version_rebuild)
    root_url = GitHubPackages.root_url(org, repo, DOCKER_PREFIX)
    image_uri = "#{root_url}/#{image_name}:#{image_tag}"

    puts
    inspect_args = ["inspect", "--raw", image_uri.to_s]
    if dry_run
      puts "#{skopeo} #{inspect_args.join(" ")} --creds=#{user}:$HOMEBREW_GITHUB_PACKAGES_TOKEN"
    end
    if !dry_run || keep_old
      inspect_args << "--creds=#{user}:#{token}"
      inspect_result = system_command(skopeo, print_stderr: false, args: inspect_args)
      base_index = inspect_result.stdout if inspect_result.status.success?

      # Order here is important.
      if !inspect_result.status.success? && !inspect_result.stderr.match?(/(name|manifest) unknown/)
        # We got an error and it was not about the tag or package being unknown.
        if warn_on_error
          opoo "#{image_uri} inspection returned an error, skipping upload!\n#{inspect_result.stderr}"
          return
        else
          odie "#{image_uri} inspection returned an error!\n#{inspect_result.stderr}"
        end
      elsif !keep_old && base_index
        # The tag already exists and we are not passing `--keep-old`.
        if warn_on_error
          opoo "#{image_uri} already exists, skipping upload!"
          # A bottle block can only pin an image index that lists every bottle in it.
          listed = JSON.parse(inspect_result.stdout).fetch("manifests", []).map do |descriptor|
            descriptor.fetch("annotations", {}).values_at("org.opencontainers.image.ref.name",
                                                          "sh.brew.bottle.digest")
          end
          bottles = bottle_hash["bottle"]["tags"].map do |bottle_tag, tag_hash|
            [GitHubPackages.version_rebuild(version, rebuild, bottle_tag), tag_hash["sha256"]]
          end
          yield Digest::SHA256.hexdigest(base_index) if block_given? && (bottles - listed).empty?
          return
        else
          odie "#{image_uri} already exists!"
        end
      end
    end

    [formula_name, org, repo, version, rebuild, version_rebuild, image_name, image_uri, base_index]
  end

  sig { params(directory: Pathname, hash: T::Hash[T.any(String, Symbol), T.untyped], filename: T.nilable(String)).returns([String, Integer]) }
  def write_hash(directory, hash, filename = nil)
    json = JSON.pretty_generate(hash)
    sha256 = Digest::SHA256.hexdigest(json)
    filename ||= sha256
    path = directory/filename
    path.unlink if path.exist?
    path.write(json)

    [sha256, json.bytesize]
  end
end
