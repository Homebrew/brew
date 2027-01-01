# typed: strict
# frozen_string_literal: true

require "utils/curl"
require "utils/github"

# Helper module for updating SPDX license data.
module SPDX
  DATA_PATH = T.let((HOMEBREW_DATA_PATH/"spdx").freeze, Pathname)
  API_URL = "https://api.github.com/repos/spdx/license-list-data/releases/latest"
  LICENSEREF_PREFIX = "LicenseRef-Homebrew-"
  ALLOWED_LICENSE_SYMBOLS = [
    :public_domain,
    :cannot_represent,
    :truncated,
  ].freeze

  @license_data = T.let(nil, T.nilable(T::Hash[String, T.untyped]))
  @exception_data = T.let(nil, T.nilable(T::Hash[String, T.untyped]))
  @license_index = T.let(nil, T.nilable(T::Hash[String, T::Boolean]))
  @exception_index = T.let(nil, T.nilable(T::Hash[String, T::Boolean]))
  @latest_tag = T.let(nil, T.nilable(String))

  sig { returns(T::Hash[String, T.untyped]) }
  def self.license_data
    @license_data ||= JSON.parse((DATA_PATH/"spdx_licenses.json").read)
  end

  sig { returns(T::Hash[String, T.untyped]) }
  def self.exception_data
    @exception_data ||= JSON.parse((DATA_PATH/"spdx_exceptions.json").read)
  end

  sig { returns(T::Hash[String, T::Boolean]) }
  def self.license_index
    @license_index ||= license_data["licenses"].to_h do |spdx_license|
      [spdx_license["licenseId"].downcase, spdx_license["isDeprecatedLicenseId"] == true]
    end
  end

  sig { returns(T::Hash[String, T::Boolean]) }
  def self.exception_index
    @exception_index ||= exception_data["exceptions"].filter_map do |spdx_exception|
      next if spdx_exception["isDeprecatedLicenseId"]

      [spdx_exception["licenseExceptionId"].downcase, true]
    end.to_h
  end

  sig { returns(String) }
  def self.latest_tag
    @latest_tag ||= GitHub::API.open_rest(API_URL)["tag_name"]
  end

  sig { params(to: Pathname).void }
  def self.download_latest_license_data!(to: DATA_PATH)
    data_url = "https://raw.githubusercontent.com/spdx/license-list-data/refs/tags/#{SPDX.latest_tag}/json/"
    Utils::Curl.curl_download("#{data_url}licenses.json", to: to/"spdx_licenses.json")
    Utils::Curl.curl_download("#{data_url}exceptions.json", to: to/"spdx_exceptions.json")
  end

  sig { params(license: T.any(String, Symbol)).returns(T::Boolean) }
  def self.valid_license?(license)
    return ALLOWED_LICENSE_SYMBOLS.include? license if license.is_a? Symbol

    SPDX.license_index.key?(license.delete_suffix("+").downcase)
  end

  sig { params(license: T.any(String, Symbol)).returns(T::Boolean) }
  def self.deprecated_license?(license)
    return false if license.is_a? Symbol

    SPDX.license_index.fetch(license.delete_suffix("+").downcase, false)
  end

  sig { params(exception: String).returns(T::Boolean) }
  def self.valid_license_exception?(exception)
    SPDX.exception_index.key?(exception.downcase)
  end

  sig {
    params(license_expression: T.nilable(LicenseExpression), forbidden_licenses: ForbiddenLicenses)
      .returns(T::Boolean)
  }
  def self.licenses_forbid_installation?(license_expression, forbidden_licenses)
    case license_expression
    when String, Symbol
      forbidden_licenses_include? license_expression, forbidden_licenses
    when Hash
      key = license_expression.keys.first
      return false if key.nil?

      case key
      when :any_of
        license_expression[key].all? { |license| licenses_forbid_installation? license, forbidden_licenses }
      when :all_of
        license_expression[key].any? { |license| licenses_forbid_installation? license, forbidden_licenses }
      else
        forbidden_licenses_include? key, forbidden_licenses
      end
    else
      false
    end
  end

  sig {
    params(
      license:            T.any(Symbol, String),
      forbidden_licenses: ForbiddenLicenses,
    ).returns(T::Boolean)
  }
  def self.forbidden_licenses_include?(license, forbidden_licenses)
    return true if forbidden_licenses.key? license

    name, version, = license_version_info license

    forbidden_licenses.each_value do |license_info|
      forbidden_name, forbidden_version, forbidden_or_later = *license_info
      next if forbidden_name != name

      return true if forbidden_or_later && forbidden_version <= version

      return true if forbidden_version == version
    end
    false
  end

  sig {
    params(
      license_expression: T.nilable(T.any(LicenseExpression, T::Array[LicenseExpression])),
    ).returns(
      [
        T::Array[T.any(String, Symbol)], T::Array[String]
      ],
    )
  }
  def self.parse_license_expression(license_expression)
    licenses = T.let([], T::Array[T.any(String, Symbol)])
    exceptions = T.let([], T::Array[String])

    case license_expression
    when String, Symbol
      licenses.push license_expression
    when Hash, Array
      if license_expression.is_a? Hash
        license_expression = license_expression.keys.filter_map do |key|
          if key.is_a? String
            licenses.push key
            exceptions.push license_expression[key][:with]
            next
          end
          license_expression[key]
        end
      end

      license_expression.each do |license|
        sub_license, sub_exception = parse_license_expression license
        licenses += sub_license
        exceptions += sub_exception
      end
    end

    [licenses, exceptions]
  end

  sig {
    params(
      license_expression: T.nilable(LicenseExpression),
      bracket:            T::Boolean,
      hash_type:          T.nilable(T.any(String, Symbol)),
    ).returns(T.nilable(String))
  }
  def self.license_expression_to_string(license_expression, bracket: false, hash_type: nil)
    case license_expression
    when String
      license_expression
    when Symbol
      LICENSEREF_PREFIX + license_expression.to_s.tr("_", "-")
    when Hash
      expressions = []

      if license_expression.keys.length == 1
        hash_type = license_expression.keys.fetch(0)
        if hash_type.is_a? String
          exception = license_expression[hash_type][:with]
          expressions.push "#{hash_type} WITH #{exception}"
        else
          expressions += license_expression[hash_type].map do |license|
            license_expression_to_string license, bracket: true, hash_type:
          end
        end
      else
        bracket = false
        license_expression.each do |expression|
          expressions.push license_expression_to_string([expression].to_h, bracket: true)
        end
      end

      operator = if hash_type == :any_of
        " OR "
      else
        " AND "
      end

      if bracket
        "(#{expressions.join operator})"
      else
        expressions.join operator
      end
    end
  end

  # String keys are SPDX IDs and symbol keys are `ALLOWED_LICENSE_SYMBOLS`, as in a formula's `license`.
  ForbiddenLicenses = T.type_alias { T::Hash[T.any(String, Symbol), T.untyped] } # rubocop:disable Homebrew/NoUnionHashKeys

  LicenseExpression = T.type_alias do
    T.any(
      String,
      Symbol,
      # String keys are SPDX IDs, e.g. `"MIT" => { with: "..." }`, and symbol keys are operators, e.g. `any_of:`.
      T::Hash[T.any(String, Symbol), T.anything], # rubocop:disable Homebrew/NoUnionHashKeys
    )
  end

  sig { params(string: T.nilable(String)).returns(T.nilable(LicenseExpression)) }
  def self.string_to_license_expression(string)
    return if string.blank?

    result = string
    result_type = nil

    and_parts = split_outside_brackets(string, "and")
    if and_parts.length > 1
      result = and_parts
      result_type = :all_of
    else
      or_parts = split_outside_brackets(string, "or")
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

  sig { params(string: String, operator: String).returns(T::Array[String]) }
  private_class_method def self.split_outside_brackets(string, operator)
    # Match whole bracketed groups first so that any operators within them are skipped.
    string.gsub(/(?<group>\((?:[^()]|\g<group>)*\))| #{operator} /i) do |match|
      match.start_with?("(") ? match : "\0"
    end.split("\0")
  end

  # The `org.opencontainers.image.licenses` OCI annotation only accepts a limited
  # length (`limit`). GHCR rejects 256-character values on OCI child manifests, so
  # the default is 255. Shorten an over-long licence to a valid prefix rather than
  # discarding it entirely. Only top-level `AND` expressions can be shortened safely:
  # a prefix of "A AND B AND ..." still holds, whereas dropping `OR` alternatives
  # would change the licence, so those fall back to `:cannot_represent`.
  sig { params(license: String, limit: Integer).returns(String) }
  def self.truncate_license(license, limit: 255)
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
  def self.license_version_info(license)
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
