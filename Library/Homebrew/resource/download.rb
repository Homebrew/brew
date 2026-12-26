# typed: strict
# frozen_string_literal: true

class Resource
  sig { override.returns(String) }
  def download_queue_type = "Resource"

  sig {
    override
      .params(
        verify_download_integrity: T::Boolean,
        timeout:                   T.nilable(T.any(Integer, Float)),
        quiet:                     T::Boolean,
        skip_patches:              T::Boolean,
      ).returns(Pathname)
  }
  def fetch(verify_download_integrity: true, timeout: nil, quiet: false, skip_patches: false)
    fetch_patches unless skip_patches

    super(verify_download_integrity:, timeout:, quiet:)
  end

  sig { override.params(filename: Pathname).void }
  def verify_download_integrity(filename)
    if filename.file? && checksum.blank? && !Homebrew::EnvConfig.no_install_from_api?
      spec = T.let(owner, T.nilable(Owner))
      spec = spec.owner while spec.is_a?(Resource)
      formula = spec.is_a?(SoftwareSpec) ? spec.owner : spec
      return super if formula.is_a?(::Formula) && spec.equal?(formula.head) && version&.head?

      if formula.is_a?(::Formula) && formula.tap&.official?
        raise ChecksumMissingError, "#{formula.full_name}: a SHA-256 checksum is required for #{url}."
      end

      # Enable for third-party taps in the next major release.
      # if formula.is_a?(::Formula) && formula.tap
      #   odeprecated "formula downloads without a checksum", "a `sha256` declaration", disable: true
      # end
    end

    super
  end

  sig { params(val: String).returns(Checksum) }
  def sha256(val)
    @checksum = Checksum.new(val)
  end

  sig { override.params(val: T.nilable(String), specs: T.anything).returns(T.nilable(String)) }
  def url(val = nil, **specs)
    return @url&.to_s if val.nil?

    specs = specs.dup
    # Don't allow this to be set.
    specs.delete(:insecure)

    specs[:insecure] = true if @insecure

    @url = URL.new(val, specs)
    @downloader = nil
    @download_strategy = @url.download_strategy
    @url.to_s
  end

  sig { override.params(val: T.nilable(T.any(String, Version))).returns(T.nilable(Version)) }
  def version(val = nil)
    return super() if val.nil?

    @version = case val
    when String
      val.blank? ? Version::NULL : Version.new(val)
    when Version
      val
    end
  end

  sig { params(val: String).returns(T::Array[String]) }
  def mirror(val)
    mirrors << val
  end

  private

  sig { override.returns(String) }
  def download_name
    owner_name = owner&.name
    resource_name = name
    if resource_name.nil?
      raise "Resource name and owner name are both nil" if owner_name.nil?

      owner_name
    else
      # Removes /s from resource names; this allows Go package names
      # to be used as resource names without confusing software that
      # interacts with {download_name}, e.g. `github.com/foo/bar`.
      escaped_name = resource_name.tr("/", "-")
      owner_name ? "#{owner_name}--#{escaped_name}" : escaped_name
    end
  end

  sig { override.returns(T::Array[String]) }
  def determine_url_mirrors
    url = self.url
    return super if url.nil?

    extra_urls = []

    # glibc-bootstrap
    if url.start_with?("https://github.com/Homebrew/glibc-bootstrap/releases/download")
      if (artifact_domain = Homebrew::EnvConfig.artifact_domain.presence)
        artifact_url = url.sub("https://github.com", artifact_domain)
        return [artifact_url] if Homebrew::EnvConfig.artifact_domain_no_fallback?

        extra_urls << artifact_url
      end

      if Homebrew::EnvConfig.bottle_domain_custom?
        tag, filename = url.split("/").last(2)
        extra_urls << "#{Homebrew::EnvConfig.bottle_domain}/glibc-bootstrap/#{tag}/#{filename}"
      end
    end

    # PyPI packages: PEP 503 – Simple Repository API <https://peps.python.org/pep-0503>
    if Homebrew::EnvConfig.non_default_variable?(:HOMEBREW_PIP_INDEX_URL) &&
       (pip_index_url = Homebrew::EnvConfig.pip_index_url.presence)
      pip_index_base_url = pip_index_url.chomp("/").chomp("/simple")
      %w[https://files.pythonhosted.org https://pypi.org].each do |base_url|
        extra_urls << url.sub(base_url, pip_index_base_url) if url.start_with?("#{base_url}/packages")
      end
    end

    [*extra_urls, *super].uniq
  end
end
