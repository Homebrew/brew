# typed: strict
# frozen_string_literal: true

require "utils/curl"
require "utils/github"
require "utils/spdx/expression"
require "utils/spdx/versions"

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

  module_function

  sig { params(to: Pathname).void }
  def download_latest_license_data!(to: DATA_PATH)
    data_url = "https://raw.githubusercontent.com/spdx/license-list-data/refs/tags/#{SPDX.latest_tag}/json/"
    Utils::Curl.curl_download("#{data_url}licenses.json", to: to/"spdx_licenses.json")
    Utils::Curl.curl_download("#{data_url}exceptions.json", to: to/"spdx_exceptions.json")
  end

  sig { params(license: T.any(String, Symbol)).returns(T::Boolean) }
  def valid_license?(license)
    return ALLOWED_LICENSE_SYMBOLS.include? license if license.is_a? Symbol

    SPDX.license_index.key?(license.delete_suffix("+").downcase)
  end

  sig { params(license: T.any(String, Symbol)).returns(T::Boolean) }
  def deprecated_license?(license)
    return false if license.is_a? Symbol

    SPDX.license_index.fetch(license.delete_suffix("+").downcase, false)
  end

  sig { params(exception: String).returns(T::Boolean) }
  def valid_license_exception?(exception)
    SPDX.exception_index.key?(exception.downcase)
  end

  sig {
    params(license_expression: T.nilable(T.any(String, Symbol, T::Hash[T.any(Symbol, String), T.untyped])),
           forbidden_licenses: T::Hash[T.any(Symbol, String), T.untyped]).returns(T::Boolean)
  }
  def licenses_forbid_installation?(license_expression, forbidden_licenses)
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
      forbidden_licenses: T::Hash[T.any(Symbol, String), T.untyped],
    ).returns(T::Boolean)
  }
  def forbidden_licenses_include?(license, forbidden_licenses)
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
end
