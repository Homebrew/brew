# typed: strict
# frozen_string_literal: true

module SPDX
  module_function

  LicenseExpression = T.type_alias do
    T.any(
      String,
      Symbol,
      T::Hash[T.any(String, Symbol), T.anything],
    )
  end

  sig { params(string: T.nilable(String)).returns(T.nilable(LicenseExpression)) }
  def string_to_license_expression(string)
    return if string.blank?

    result = string
    result_type = nil

    and_parts = string.split(/ and (?![^(]*\))/i)
    if and_parts.length > 1
      result = and_parts
      result_type = :all_of
    else
      or_parts = string.split(/ or (?![^(]*\))/i)
      if or_parts.length > 1
        result = or_parts
        result_type = :any_of
      end
    end

    if result_type
      result.map! do |part|
        part = part[1..-2] if part[0] == "(" && part[-1] == ")"
        string_to_license_expression(part)
      end
      { result_type => result }
    else
      with_parts = string.split(/ with /i, 2)
      if with_parts.length > 1
        { with_parts.first => { with: with_parts.second } }
      else
        return result unless result.start_with?(LICENSEREF_PREFIX)

        license_sym = result.delete_prefix(LICENSEREF_PREFIX).downcase.tr("-", "_").to_sym
        ALLOWED_LICENSE_SYMBOLS.include?(license_sym) ? license_sym : result
      end
    end
  end

  # The `org.opencontainers.image.licenses` OCI annotation only accepts a limited
  # length (`limit`). GHCR rejects 256-character values on OCI child manifests, so
  # the default is 255. Shorten an over-long licence to a valid prefix rather than
  # discarding it entirely. Only top-level `AND` expressions can be shortened safely:
  # a prefix of "A AND B AND ..." still holds, whereas dropping `OR` alternatives
  # would change the licence, so those fall back to `:cannot_represent`.
  sig { params(license: String, limit: Integer).returns(String) }
  def truncate_license(license, limit: 255)
    return license if license.length <= limit

    fallback = license_expression_to_string(:cannot_represent) || license

    # Split on top-level `AND`, re-joining any segment split inside a bracketed
    # sub-expression so each part stays a valid, balanced licence. A single part
    # means a top-level `OR` (or a lone licence) that cannot be safely shortened.
    parts = T.let([], T::Array[String])
    license.split(" AND ").each do |segment|
      previous = parts.last
      if previous && previous.count("(") > previous.count(")")
        parts[-1] = "#{previous} AND #{segment}"
      else
        parts << segment
      end
    end
    return fallback if parts.length < 2

    marker = license_expression_to_string(:truncated) || "truncated"
    kept = T.let([], T::Array[String])
    parts.each do |part|
      break if [*kept, part, marker].join(" AND ").length > limit

      kept << part
    end
    return fallback if kept.empty?

    [*kept, marker].join(" AND ")
  end

  sig {
    params(
      license: T.any(String, Symbol),
    ).returns(
      T.any(
        [T.any(String, Symbol)],
        [String, T.nilable(String), T::Boolean],
      ),
    )
  }
  def license_version_info(license)
    return [license] if ALLOWED_LICENSE_SYMBOLS.include? license

    match = license.match(/-(?<version>[0-9.]+)(?:-.*?)??(?<or_later>\+|-only|-or-later)?$/)
    return [license] if match.blank?

    license_name = license.to_s.split(match[0].to_s).first
    or_later = match["or_later"].present? && %w[+ -or-later].include?(match["or_later"])

    # [name, version, later versions allowed?]
    # e.g. GPL-2.0-or-later --> ["GPL", "2.0", true]
    [license_name, match["version"], or_later]
  end
end
