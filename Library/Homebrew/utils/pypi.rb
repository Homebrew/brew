# typed: strict
# frozen_string_literal: true

require "release_cooldown"
require "resource"
require "utils/output"
require "utils/ast"
require "utils/path"
require "time"
require "sandbox"
require "utils/pypi/pip"
require "utils/pypi/resources"

# Helper functions for updating PyPI resources.
module PyPI
  extend Utils::Output::Mixin

  PYTHONHOSTED_URL_PREFIX = "https://files.pythonhosted.org/packages/"
  private_constant :PYTHONHOSTED_URL_PREFIX

  # Represents a PyPI package by name, extras and version.
  class Package
    sig { returns(String) }
    attr_reader :name

    sig { returns(T::Array[String]) }
    attr_reader :extras

    sig { returns(T.nilable(String)) }
    attr_reader :version

    # Whether the package was requested as a URL or local source instead of from PyPI.
    sig { returns(T::Boolean) }
    attr_reader :direct

    sig {
      params(package_string: String, reported_archive: T.nilable([String, String]), direct: T::Boolean).void
    }
    def initialize(package_string, reported_archive: nil, direct: false)
      name, _, version = package_string.partition("==")
      extras = name[/\[(.+)\]$/, 1]&.split(",") || []
      name = PyPI.normalize_python_package(name.sub(/\[.+\]$/, ""))

      @name = T.let(name, String)
      @extras = T.let(extras, T::Array[String])
      @version = T.let(version.presence, T.nilable(String))
      @pypi_info = T.let(nil, T.nilable(T::Array[String]))
      @reported_archive = reported_archive
      @direct = direct
    end

    sig { returns(String) }
    def to_s
      out = name
      out += "[#{extras.join(",")}]" if extras.present?
      out += "==#{version}" if version.present?
      out
    end

    sig { params(other: Package).returns(T::Boolean) }
    def same_package?(other)
      # These names are pre-normalized, so we can compare them directly.
      name == other.name
    end

    # Compare only names so we can use .include? and .uniq on a Package array
    sig { params(other: T.anything).returns(T::Boolean) }
    def ==(other)
      case other
      when Package
        same_package?(other)
      else
        false
      end
    end
    alias eql? ==

    sig { returns(Integer) }
    def hash
      name.hash
    end

    sig { params(other: Package).returns(T.nilable(Integer)) }
    def <=>(other)
      name <=> other.name
    end

    # Get name, URL, SHA-256 checksum and version for a given package.
    sig {
      params(ignore_errors: T::Boolean, existing_resource: T.nilable(Resource)).returns(T.nilable(T::Array[String]))
    }
    def pypi_info(ignore_errors: false, existing_resource: nil)
      return @pypi_info if @pypi_info.present?

      if (resource_name = existing_resource&.name) && (url = existing_resource.url) &&
         (checksum = existing_resource.checksum&.hexdigest) &&
         @reported_archive == [url, checksum] && existing_resource.version.to_s == version
        return [resource_name, url, checksum, existing_resource.version.to_s]
      end

      @pypi_info = PyPI.release_info(name, version, ignore_errors:)
    end
  end

  # Get the normalised package name from a pip requirement.
  # Extras, version specifiers and environment markers are left for pip to parse.
  sig { params(requirement: String).returns(String) }
  def self.requirement_name(requirement)
    normalize_python_package(requirement[/\A[\w.-]+/].to_s)
  end

  # Get name, URL, SHA-256 checksum and version for a release on PyPI.
  # Use the latest release if no version is given.
  sig {
    params(name: String, version: T.nilable(T.any(String, Version)), ignore_errors: T::Boolean)
      .returns(T.nilable(T::Array[String]))
  }
  def self.release_info(name, version, ignore_errors: false)
    metadata_url = if version.present?
      "https://pypi.org/pypi/#{name}/#{version}/json"
    else
      "https://pypi.org/pypi/#{name}/json"
    end
    result = Utils::Curl.curl_output(metadata_url, "--location", "--fail")

    return unless result.status.success?

    begin
      json = JSON.parse(result.stdout)
    rescue JSON::ParserError
      return
    end

    dist = json["urls"].find do |url|
      url["packagetype"] == "sdist"
    end

    # If there isn't an sdist, we use the first pure Python3 or universal wheel
    if dist.nil?
      dist = json["urls"].find do |url|
        url["filename"].match?("[.-]py3[^-]*-none-any.whl$")
      end
    end

    if dist.nil?
      return ["", "", "", "", "no suitable source distribution on PyPI"] if ignore_errors

      onoe "#{name} exists on PyPI but lacks a suitable source distribution"
      return
    end

    [
      normalize_python_package(json["info"]["name"]), dist["url"],
      dist["digests"]["sha256"], json["info"]["version"]
    ]
  end

  sig { params(url: String).returns([String, String]) }
  private_class_method def self.name_and_version_from_url(url)
    name, version = File.basename(url).match(/^(.+)-([a-z\d.]+?)(?:.tar.gz|.zip)$/)&.captures
    raise ArgumentError, "Package should be a valid PyPI URL" if name.nil? || version.nil?

    [normalize_python_package(name), version]
  end

  # Get the pip requirement for a package, which can also be a PyPI distribution URL.
  sig { params(package: String).returns(String) }
  def self.package_requirement(package)
    return package unless package.start_with?(PYTHONHOSTED_URL_PREFIX)

    name_and_version_from_url(package).join("==")
  end

  sig { params(url: String, version: T.any(String, Version)).returns(T.nilable(String)) }
  def self.update_pypi_url(url, version)
    return unless url.start_with?(PYTHONHOSTED_URL_PREFIX)

    name, = name_and_version_from_url(url)
    release_info(name, version)&.fetch(1)
  rescue ArgumentError
    nil
  end

  # Combine resolver inputs while rejecting ambiguous versions before invoking pip.
  sig {
    params(main_package: T.nilable(T.any(String, Resource)), extra_packages: T::Array[String])
      .returns(T::Array[T.any(String, Resource)])
  }
  def self.input_packages(main_package, extra_packages)
    # Leave parsing requirements to pip, which would accept URLs too.
    url_package = extra_packages.find { |package| package.include?("@") || package.include?("://") }
    odie "\"#{url_package}\" is not available on PyPI." if url_package

    versions = T.let({}, T::Hash[String, String])
    [main_package, *extra_packages].compact.select do |requirement|
      # Only compare names and `==` versions, as pip handles other specifiers and markers.
      next true if requirement.to_s.match?(/[<>!~;(]/)

      name, _, version = requirement.to_s.partition("==")
      name = normalize_python_package(name.sub(/\[.+\]$/, ""))
      existing_version = versions[name]
      if existing_version && existing_version != version
        odie "Conflicting versions specified for the `#{name}` package: #{existing_version}, #{version}"
      end

      versions[name] = version
      existing_version.nil?
    end
  end

  # Get the pip requirement for the main package, using the stable source if it is not on PyPI.
  sig {
    params(formula: Formula, package_name: T.nilable(String), version: T.nilable(String), ignore_cooldown: T::Boolean)
      .returns(T.nilable(T.any(String, Resource)))
  }
  def self.main_package(formula, package_name: nil, version: nil, ignore_cooldown: false)
    return if package_name == ""

    stable = formula.stable
    stable_url = stable&.url
    if package_name.present?
      pinned_version = version.presence || formula.version.to_s.presence
      return package_name if pinned_version.nil?

      stable_fallback = version.blank? && stable && stable_url &&
                        !stable_url.start_with?(PYTHONHOSTED_URL_PREFIX) &&
                        !stable.downloader.is_a?(VCSDownloadStrategy)
    elsif stable.nil? || stable_url.nil?
      odie "#{formula.full_name} has no stable URL to determine the main Python package from."
    elsif stable_url.start_with?(PYTHONHOSTED_URL_PREFIX)
      package_name, url_version = name_and_version_from_url(stable_url)
      pinned_version = version.presence || url_version
    else
      return stable.downloader.is_a?(VCSDownloadStrategy) ? stable.resource : stable_url
    end

    requirement_name = self.requirement_name(package_name)
    if stable_fallback && release_info(requirement_name, pinned_version, ignore_errors: true).nil?
      source_url = stable_url
    elsif ignore_cooldown
      # A cooldown-exempt main package (third-party taps only) is passed by its direct
      # sdist URL so pip's index upload-time filter cannot hide a just-published release;
      # its dependencies stay index-resolved and cooled.
      source_url = release_info(requirement_name, pinned_version)&.fetch(1)
    end

    source_url.present? ? "#{package_name} @ #{source_url}" : "#{package_name}==#{pinned_version}"
  end
end
