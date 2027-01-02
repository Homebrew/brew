# typed: strict
# frozen_string_literal: true

require "extend/ENV/sensitive"
require "timeout"
require "utils/timer"

# Strategy for downloading files using `curl`.
#
# @api public
class CurlDownloadStrategy < AbstractFileDownloadStrategy
  include Utils::Curl

  # url, basename, time, file_size, content_type, is_redirection
  URLMetadata = T.type_alias { [String, String, T.nilable(Time), T.nilable(Integer), T.nilable(String), T::Boolean] }

  # Formulae and casks can use either key type, as cookie names are only interpolated.
  Cookies = T.type_alias { T::Hash[T.any(String, Symbol), String] } # rubocop:disable Homebrew/NoUnionHashKeys

  sig { returns(T::Array[String]) }
  attr_reader :mirrors

  # Formula `url` specs reach download strategies as arbitrary options.
  sig {
    params(
      url:        String,
      name:       String,
      version:    T.nilable(T.any(String, Version)),
      mirrors:    T::Array[String],
      cookies:    T.nilable(Cookies),
      referer:    T.nilable(T.any(String, URI::Generic)),
      user:       T.nilable(String),
      user_agent: T.nilable(T.any(String, Symbol)),
      header:     T.nilable(String),
      headers:    T.nilable(T::Array[String]),
      meta:       T.anything,
    ).void
  }
  def initialize(url, name, version, mirrors: [], cookies: nil, referer: nil, user: nil, user_agent: nil,
                 header: nil, headers: nil, **meta)
    @try_partial = T.let(true, T::Boolean)
    @defer_filename = T.let(false, T::Boolean)
    @resolved_info_cache = T.let({}, T::Hash[String, URLMetadata])
    @expand_deferred_environment = T.let(false, T::Boolean)
    @mirrors = mirrors
    @file_size = T.let(nil, T.nilable(Integer))
    @last_modified = T.let(nil, T.nilable(Time))
    @fetch_end_time = T.let(nil, T.nilable(Time))

    # Merge `:header` with `:headers`.
    headers ||= []
    headers << header if header

    custom_user_agent = user_agent if user_agent != :default
    # Redirects can strip headers after the queue has keyed the download.
    use_download_headers = instance_of?(CurlDownloadStrategy) && url.start_with?("http://", "https://") &&
                           url.exclude?(EnvSensitive::DEFERRED_PLACEHOLDER_PREFIX) && mirrors.empty? &&
                           Homebrew::EnvConfig.artifact_domain.blank? &&
                           [headers, user, cookies, referer, custom_user_agent].none?(&:present?)
    @use_download_headers = T.let(use_download_headers, T::Boolean)
    super
  end

  sig { returns(T::Boolean) }
  def use_download_headers? = @use_download_headers

  sig { override.returns(Pathname) }
  def temporary_path
    return @temporary_path if @temporary_path
    return super unless use_download_headers?

    # Resume incomplete files named by earlier versions of brew.
    @temporary_path = if Dir.glob("#{cache_prefix}--*.incomplete").empty?
      Pathname("#{cache_prefix}.incomplete")
    else
      super
    end
  end

  sig { returns(T::Boolean) }
  def cache_empty?
    Dir.glob("#{cache_prefix}--*").empty?
  end

  sig { override.returns(T.nilable(Integer)) }
  def total_size
    @file_size
  end

  sig { override.returns(T.nilable(Integer)) }
  def fetched_size
    if use_download_headers? && @cached_location.nil?
      size = File.size?(temporary_path)
      return size if size || cache_empty?
    end
    super
  end

  sig { override.void }
  def clear_cache
    super if !use_download_headers? || !cache_empty?
    rm_rf(temporary_path)
  end

  sig { void }
  def allow_deferred_environment_expansion!
    @expand_deferred_environment = true
  end
end

require_relative "curl_download_strategy/fetch"
require_relative "curl_download_strategy/metadata"
require_relative "curl_download_strategy/request"
