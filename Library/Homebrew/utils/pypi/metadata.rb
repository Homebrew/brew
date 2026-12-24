# typed: strict
# frozen_string_literal: true

module PyPI
  class Package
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
end
