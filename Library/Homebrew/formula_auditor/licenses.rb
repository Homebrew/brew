# typed: strict
# frozen_string_literal: true

module Homebrew
  class FormulaAuditor
    PERMITTED_LICENSE_MISMATCHES = T.let({
      "AGPL-3.0" => ["AGPL-3.0-only", "AGPL-3.0-or-later"],
      "GPL-2.0"  => ["GPL-2.0-only",  "GPL-2.0-or-later"],
      "GPL-3.0"  => ["GPL-3.0-only",  "GPL-3.0-or-later"],
      "LGPL-2.1" => ["LGPL-2.1-only", "LGPL-2.1-or-later"],
      "LGPL-3.0" => ["LGPL-3.0-only", "LGPL-3.0-or-later"],
    }.freeze, T::Hash[String, T::Array[String]])

    # The following licenses are non-free/open based on multiple sources (e.g. Debian, Fedora, FSF, OSI, ...)
    INCOMPATIBLE_LICENSES = [
      "Aladdin",    # https://www.gnu.org/licenses/license-list.html#Aladdin
      "CPOL-1.02",  # https://www.gnu.org/licenses/license-list.html#cpol
      "gSOAP-1.3b", # https://salsa.debian.org/ellert/gsoap/-/blob/HEAD/debian/copyright
      "JSON",       # https://wiki.debian.org/DFSGLicenses#JSON_evil_license
      "MS-LPL",     # https://github.com/spdx/license-list-XML/issues/1432#issuecomment-1077680709
      "OPL-1.0",    # https://wiki.debian.org/DFSGLicenses#Open_Publication_License_.28OPL.29_v1.0
    ].freeze
    INCOMPATIBLE_LICENSE_PREFIXES = [
      "BUSL",     # https://spdx.org/licenses/BUSL-1.1.html#notes
      "CC-BY-NC", # https://people.debian.org/~bap/dfsg-faq.html#no_commercial
      "Elastic",  # https://www.elastic.co/licensing/elastic-license#Limitations
      "SSPL",     # https://fedoraproject.org/wiki/Licensing/SSPL#License_Notes
    ].freeze

    sig { void }
    def audit_license
      if formula.license.present?
        licenses, exceptions = SPDX.parse_license_expression formula.license

        check_incompatible_licenses(licenses)

        non_standard_licenses = licenses.reject { |license| SPDX.valid_license? license }
        if non_standard_licenses.present?
          problem <<~EOS
            Formula #{formula.name} contains non-standard SPDX licenses: #{non_standard_licenses}.
            For a list of valid licenses check: #{Formatter.url("https://spdx.org/licenses/")}
          EOS
        end

        if @strict || @core_tap
          deprecated_licenses = licenses.select do |license|
            SPDX.deprecated_license? license
          end
          if deprecated_licenses.present?
            problem <<~EOS
              Formula #{formula.name} contains deprecated SPDX licenses: #{deprecated_licenses}.
              You may need to add `-only` or `-or-later` for GNU licenses (e.g. `GPL`, `LGPL`, `AGPL`, `GFDL`).
              For a list of valid licenses check: #{Formatter.url("https://spdx.org/licenses/")}
            EOS
          end
        end

        invalid_exceptions = exceptions.reject { |exception| SPDX.valid_license_exception? exception }
        if invalid_exceptions.present?
          problem <<~EOS
            Formula #{formula.name} contains invalid or deprecated SPDX license exceptions: #{invalid_exceptions}.
            For a list of valid license exceptions check:
              #{Formatter.url("https://spdx.org/licenses/exceptions-index.html")}
          EOS
        end

        return unless @online

        check_github_license(licenses)

      elsif @core_tap && !formula.disabled?
        problem "Formulae in homebrew/core must specify a license."
      end
    end

    sig { void }
    def audit_relicensed_formulae
      return unless @core_tap

      relicensed_version = formula.tap&.audit_exception :relicensed_formulae_versions, formula.name
      return unless relicensed_version.is_a?(String)
      return if formula.version < Version.new(relicensed_version)

      problem "#{formula.name} was relicensed to a non-open-source license from version #{relicensed_version}. " \
              "It must not be upgraded to version #{relicensed_version} or newer."
    end

    private

    sig { params(licenses: T::Array[T.any(String, Symbol)]).void }
    def check_incompatible_licenses(licenses)
      incompatible_licenses = licenses.select do |license|
        license.to_s.start_with?(*INCOMPATIBLE_LICENSE_PREFIXES) || INCOMPATIBLE_LICENSES.include?(license.to_s)
      end
      return if incompatible_licenses.blank? || !@core_tap

      problem <<~EOS
        Formula #{formula.name} contains incompatible licenses: #{incompatible_licenses}.
        Formulae in homebrew/core must either use a Debian Free Software Guidelines license
        or be released into the public domain: #{Formatter.url("https://docs.brew.sh/Licence-Guidelines")}
      EOS
    end

    sig { params(licenses: T::Array[T.any(String, Symbol)]).void }
    def check_github_license(licenses)
      user, repo = get_repo_data(%r{https?://github\.com/([^/]+)/([^/]+)/?.*})
      return if user.blank? || repo.blank?

      stable = formula.stable
      raise "Stable is nil for formula #{formula.name}" if stable.nil?

      url = stable.url
      raise "Stable URL is nil for formula #{formula.name}" if url.nil?

      tag = SharedAudits.github_tag_from_url(url)
      tag ||= stable.specs[:tag]
      github_license = GitHub.get_repo_license(user, repo, ref: tag)
      return unless github_license
      return if (licenses + ["NOASSERTION"]).include?(github_license)
      return if PERMITTED_LICENSE_MISMATCHES[github_license]&.intersect?(licenses)
      return if formula.tap&.audit_exception :permitted_formula_license_mismatches, formula.name

      problem "Formula license #{licenses} does not match GitHub license #{Array(github_license)}."
    end
  end
end
