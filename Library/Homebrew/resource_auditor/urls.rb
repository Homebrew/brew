# typed: strict
# frozen_string_literal: true

module Homebrew
  class ResourceAuditor
    sig { returns(T::Array[String]) }
    def self.curl_deps
      @curl_deps ||= begin
        ["curl"] + ::Formula["curl"].recursive_dependencies.map(&:name).uniq
      rescue FormulaUnavailableError
        []
      end
    end

    sig { void }
    def audit_resource_name_matches_pypi_package_name_in_url
      return unless url!.match?(%r{^https?://files\.pythonhosted\.org/packages/})
      # Skip the top-level package name as we only care about `resource "foo"` blocks.
      return if name == owner!.name

      if url!.end_with? ".whl"
        path = URI(url!).path
        return if path.blank?

        pypi_package_name = File.basename(path).split("-", 2).fetch(0)
      else
        url =~ %r{/(?<package_name>[^/]+)-}
        pypi_package_name = Regexp.last_match(:package_name).to_s
      end

      pypi_package_name = pypi_package_name.gsub(/[_.]/, "-")

      return if name.to_s.casecmp(pypi_package_name.to_s)&.zero?

      problem "`resource` name should be '#{pypi_package_name}' to match the PyPI package name"
    end

    sig { void }
    def audit_urls
      urls = [url.to_s] + mirrors

      curl_dep = curl_dep?
      # Ideally `ca-certificates` would not be excluded here, but sourcing a HTTP mirror was tricky.
      # Instead, we have logic elsewhere to pass `--insecure` to curl when downloading the certs.
      # TODO: try remove the OS/env conditional
      if Homebrew::SimulateSystem.simulating_or_running_on_macos? && spec_name == :stable &&
         owner!.name != "ca-certificates" && curl_dep && !urls.find { |u| u.start_with?("http://") }
        problem "Should always include at least one HTTP mirror"
      end

      return unless @online

      urls.each do |url|
        next if !@strict && mirrors.include?(url)

        strategy = DownloadStrategyDetector.detect(url, using)
        if strategy <= CurlDownloadStrategy && !url.start_with?("file")

          raise HomebrewCurlDownloadStrategyError, url if
            strategy <= HomebrewCurlDownloadStrategy && !Utils::Path.formula_any_version_installed?("curl")

          # Skip ftp.gnu.org audit, upstream has asked us to reduce load.
          # See issue: https://github.com/Homebrew/brew/issues/20456
          next if url.match?(%r{^https?://ftp\.gnu\.org/.+})

          # Skip https audit for curl dependencies
          if !curl_dep && (http_content_problem = curl_check_http_content(
            url,
            "source URL",
            specs:             specs.slice(:header, :referer, :user, :user_agent),
            use_homebrew_curl: @use_homebrew_curl,
          ))
            problem http_content_problem
          end
        elsif strategy <= GitDownloadStrategy
          attempts = 0
          remote_exists = T.let(false, T::Boolean)
          while !remote_exists && attempts < Homebrew::EnvConfig.curl_retries.to_i
            remote_exists = Utils::Git.remote_exists?(url)
            attempts += 1
          end
          problem "The URL #{url} is not a valid Git URL" unless remote_exists
        elsif strategy <= SubversionDownloadStrategy
          next unless Utils::Svn.available?

          problem "The URL #{url} is not a valid SVN URL" unless Utils::Svn.remote_exists? url
        end
      end
    end

    # `curl` dependencies must be fetchable before `ca-certificates`, so at least
    # one mirror must serve the expected file over plain HTTP.
    sig { void }
    def audit_curl_dep_http_mirror
      return unless @online
      return if spec_name != :stable
      # Only audit the formula's own source, not its `resource` blocks.
      return if name != owner!.name
      return unless curl_dep?

      checksum = self.checksum
      return if checksum.nil?

      http_mirrors = mirrors.select { |mirror| mirror.start_with?("http://") }
      return if http_mirrors.empty?

      working_mirror = http_mirrors.find do |mirror|
        details = curl_http_content_headers_and_checksum(
          mirror,
          hash_needed:       true,
          use_homebrew_curl: @use_homebrew_curl,
          # Fail rather than follow an HTTPS redirect, so a successful request
          # with a matching checksum proves the bytes came over plain HTTP.
          specs:             { proto_redir: "=http" },
        )

        # Reject an explicit HTTPS `final_url` as defence-in-depth; a relative or
        # HTTP `Location` from an HTTP-to-HTTP redirect is fine.
        http_status_ok?(details[:status_code]) &&
          !details[:final_url].to_s.start_with?("https://") &&
          details[:file_hash] == checksum.hexdigest
      end
      return if working_mirror

      problem "`curl` dependencies must have a working HTTP mirror that serves " \
              "the expected checksum over plain HTTP."
    end

    private

    sig { returns(T::Boolean) }
    def curl_dep?
      self.class.curl_deps.include?(owner!.name)
    end
  end
end
