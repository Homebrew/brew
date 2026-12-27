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

  # Represents a Python package.
  # This package can be a PyPI package (either by name/version or PyPI distribution URL),
  # or it can be a non-PyPI URL.
  class Package
    include Utils::Output::Mixin

    # The Python formula used to resolve package metadata.
    sig { params(python_name: String).void }
    attr_writer :python_name

    sig {
      params(package_string: String, is_url: T::Boolean, python_name: String, resource: T.nilable(Resource),
             reported_archive: T.nilable([String, String])).void
    }
    def initialize(package_string, is_url: false, python_name: "python", resource: nil, reported_archive: nil)
      @pypi_info = T.let(nil, T.nilable(T::Array[String]))
      @package_string = package_string
      @is_url = is_url
      @is_pypi_url = T.let(package_string.start_with?(PYTHONHOSTED_URL_PREFIX), T::Boolean)
      @python_name = python_name
      @resource = resource
      @reported_archive = reported_archive
    end

    sig { returns(T.nilable(String)) }
    def name
      basic_metadata if @name.blank?
      @name
    end

    sig { returns(T.nilable(T::Array[String])) }
    def extras
      basic_metadata if @extras.blank?
      @extras
    end

    sig { returns(T.nilable(String)) }
    def version
      basic_metadata if @version.blank?
      @version
    end

    sig { params(new_version: String).void }
    def version=(new_version)
      raise ArgumentError, "can't update version for non-PyPI packages" unless valid_pypi_package?

      @version = T.let(new_version, T.nilable(String))
    end

    sig { returns(T::Boolean) }
    def valid_pypi_package?
      @is_pypi_url || !@is_url
    end

    sig { returns(String) }
    def to_s
      if valid_pypi_package? && (out = name)
        if (pypi_extras = extras.presence)
          out += "[#{pypi_extras.join(",")}]"
        end
        out += "==#{version}" if version.present?
        out
      else
        @package_string
      end
    end

    # The source resource or package requirement to inspect with pip.
    sig { returns(T.any(String, Resource)) }
    def requirement
      return to_s if valid_pypi_package?

      @resource || @package_string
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

    # Get name, URL, SHA-256 checksum and latest version for a given package.
    # This only works for packages from PyPI or from a PyPI URL; packages
    # derived from non-PyPI URLs will produce `nil` here.
    sig {
      params(new_version: T.nilable(T.any(String, Version)), ignore_errors: T::Boolean,
             existing_resource: T.nilable(Resource))
        .returns(T.nilable(T::Array[String]))
    }
    def pypi_info(new_version: nil, ignore_errors: false, existing_resource: nil)
      return unless valid_pypi_package?
      return @pypi_info if @pypi_info.present? && new_version.blank?

      new_version ||= version
      if (resource_name = existing_resource&.name) && (url = existing_resource.url) &&
         (checksum = existing_resource.checksum&.hexdigest) &&
         @reported_archive == [url, checksum] && existing_resource.version.to_s == new_version.to_s
        return [resource_name, url, checksum, new_version.to_s]
      end

      metadata_url = if new_version.present?
        "https://pypi.org/pypi/#{name}/#{new_version}/json"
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

      @pypi_info = [
        PyPI.normalize_python_package(json["info"]["name"]), dist["url"],
        dist["digests"]["sha256"], json["info"]["version"]
      ]
    end

    private

    # Returns [name, [extras], version] for this package.
    sig { returns(T.nilable(T.any(String, T::Array[String]))) }
    def basic_metadata
      if @is_pypi_url
        if (match = File.basename(@package_string).match(/^(.+)-([a-z\d.]+?)(?:.tar.gz|.zip)$/))
          name = match[1]
          version = match[2]
        end
        raise ArgumentError, "Package should be a valid PyPI URL" if name.nil? || version.nil?

        @name ||= T.let(PyPI.normalize_python_package(name), T.nilable(String))
        @extras ||= T.let([], T.nilable(T::Array[String]))
        @version ||= T.let(version, T.nilable(String))
      elsif @is_url
        require "formula"
        Formula[@python_name].ensure_installed!

        # The URL might be a source distribution hosted somewhere;
        # try and use `pip install -q --no-deps --dry-run --report ...` to get its
        # name and version.
        # Note that this is different from the (similar) `pip install --report` we
        # do below, in that it uses `--no-deps` because we only care about resolving
        # this specific URL's project metadata.
        command =
          [Utils::Path.formula_opt_libexec(@python_name)/"bin/python", "-m", "pip", "install", "-q", "--no-deps",
           "--dry-run", "--ignore-installed", "--report", "/dev/stdout", requirement]
        pip_output = begin
          PyPI.pip_output(command)
        rescue ErrorDuringExecution
          raise ArgumentError, <<~EOS
            Unable to determine metadata for "#{@package_string}" because of a failure when running
            `#{PyPI.format_pip_command(command)}`.
          EOS
        end

        metadata = JSON.parse(pip_output)["install"].first["metadata"]

        @name ||= T.let(PyPI.normalize_python_package(metadata["name"]), T.nilable(String))
        @extras ||= T.let([], T.nilable(T::Array[String]))
        @version ||= T.let(metadata["version"], T.nilable(String))
      else
        name, _, version = @package_string.partition("==")
        extras = name[/\[(.+)\]$/, 1]&.split(",") || []
        name = name.sub(/\[.+\]$/, "")

        @name ||= T.let(PyPI.normalize_python_package(name), T.nilable(String))
        @extras ||= extras
        @version ||= version.presence
      end
    end
  end

  sig { params(url: String, version: T.any(String, Version)).returns(T.nilable(String)) }
  def self.update_pypi_url(url, version)
    package = Package.new url, is_url: true

    return unless package.valid_pypi_package?

    _, url = package.pypi_info(new_version: version)
    url
  rescue ArgumentError
    nil
  end

  # Combine resolver inputs while rejecting ambiguous versions before invoking pip.
  sig {
    params(main_package: T.nilable(Package), extra_packages: T::Array[Package], ignore_non_pypi_packages: T::Boolean)
      .returns(T::Array[Package])
  }
  def self.input_packages(main_package, extra_packages, ignore_non_pypi_packages:)
    input_packages = Array(main_package)
    extra_packages.each do |extra_package|
      if !extra_package.valid_pypi_package? && !ignore_non_pypi_packages
        odie "\"#{extra_package}\" is not available on PyPI."
      end

      input_packages.each do |existing_package|
        if existing_package.same_package?(extra_package) && existing_package.version != extra_package.version
          odie "Conflicting versions specified for the `#{extra_package.name}` package: " \
               "#{existing_package.version}, #{extra_package.version}"
        end
      end

      input_packages << extra_package unless input_packages.include? extra_package
    end

    input_packages
  end

  sig {
    params(formula: Formula, package_name: T.nilable(String), version: T.nilable(String), python_name: String)
      .returns(T.nilable(Package))
  }
  def self.main_package(formula, package_name: nil, version: nil, python_name: "python")
    stable = formula.stable
    stable_url = stable&.url
    if package_name.present?
      package_string = package_name
      package_string += "==#{formula.version}" if version.blank? && formula.version.present?
      package = Package.new(package_string, python_name:)
      if stable && stable_url && package_string != package_name &&
         !stable_url.start_with?(PYTHONHOSTED_URL_PREFIX) && !stable.downloader.is_a?(VCSDownloadStrategy) &&
         package.pypi_info(ignore_errors: true).nil?
        Package.new("#{package_name} @ #{stable_url}", is_url: true, python_name:)
      else
        package
      end
    elsif package_name == ""
      nil
    else
      if stable.nil? || stable_url.nil?
        odie "#{formula.full_name} has no stable URL to determine the main Python package from."
      end

      Package.new(stable_url, is_url: true, python_name:,
                  resource: (stable.resource if stable.downloader.is_a?(VCSDownloadStrategy)))
    end
  end

  sig { params(contents: String).returns(T::Hash[String, String]) }
  def self.resource_blocks_from_formula(contents)
    blocks = {}
    _processed_source, root_node = Utils::AST.process_source(contents)
    return blocks if root_node.nil?

    root_node.each_node(:block) do |node|
      next unless Utils::AST.call_node_match?(node, name: :resource, type: :block_call)

      send_node = node.send_node
      name_node = send_node.arguments.first
      next if name_node.blank? || !name_node.str_type?

      resource_name = name_node.str_content
      blocks[resource_name] = node.location.expression.source
    end

    blocks
  end

  # Point a resource block at a new archive while keeping its patches, comments and other stanzas.
  # Returns `nil` if the block would still describe the previous archive.
  sig { params(name: String, block: String, url: String, checksum: String).returns(T.nilable(String)) }
  def self.update_resource_block(name, block, url:, checksum:)
    formula_ast = Utils::AST::FormulaAST.new("class Foo < Formula\n  #{block}\nend")
    return unless [:url, :sha256].all? { |stanza| formula_ast.resource_stanza?(name, stanza) }
    return if [:mirror, :version].any? { |stanza| formula_ast.resource_stanza?(name, stanza) }

    formula_ast.replace_resource_stanza_value(name, :url, url)
    formula_ast.replace_resource_stanza_value(name, :sha256, checksum)
    resource_blocks_from_formula(formula_ast.process)[name]
  end
end
