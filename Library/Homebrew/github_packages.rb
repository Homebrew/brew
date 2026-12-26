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
  VALID_OCI_TAG_REGEX = /\A[a-zA-Z0-9_][a-zA-Z0-9._-]{0,127}\z/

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
  private_constant :MANIFEST_SIZE_LIMIT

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

  private

  sig {
    params(blobs: Pathname, platform_hash: T::Hash[T.any(String, Symbol), String], local_file: String)
      .returns([String, Integer])
  }
  def write_image_config(blobs, platform_hash, local_file)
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
    write_hash(blobs, image_config)
  end
end

require_relative "github_packages/upload"
require_relative "github_packages/names"
require_relative "github_packages/image"
require_relative "github_packages/schemas"
require_relative "github_packages/validation"
