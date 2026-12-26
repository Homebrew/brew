# typed: strict
# frozen_string_literal: true

require "utils/interrupts"

require "digest/sha2"
require "downloadable"
require "fileutils"
require "unpack_strategy"
require "cask/cache"
require "cask/caskroom"
require "cask/quarantine"
require "cask/utils"
require "utils/path"

module Cask
  # A download corresponding to a {Cask}.
  class Download
    include Downloadable

    include Context

    sig { returns(::Cask::Cask) }
    attr_reader :cask

    sig {
      params(
        cask:        ::Cask::Cask,
        require_sha: T::Boolean,
      ).void
    }
    def initialize(cask, require_sha: false)
      super()

      @cask = cask
      @require_sha = require_sha
    end

    sig { override.returns(T.nilable(::URL)) }
    def url
      return if (cask_url = cask.url).nil?

      @url ||= ::URL.new(cask_url.to_s, cask_url.specs)
    end

    sig { override.returns(T.nilable(::Checksum)) }
    def checksum
      sha256 = cask.sha256
      @checksum ||= sha256 if sha256.is_a?(::Checksum)
    end

    sig { override.returns(T.nilable(Version)) }
    def version
      return unless (cask_version = cask.version)

      @version ||= Version.new(cask_version)
    end

    sig {
      override
        .params(quiet:                     T.nilable(T::Boolean),
                verify_download_integrity: T::Boolean,
                timeout:                   T.nilable(T.any(Integer, Float)))
        .returns(Pathname)
    }
    def fetch(quiet: nil, verify_download_integrity: true, timeout: nil)
      verify_has_sha
      downloader.quiet! if quiet

      begin
        super(verify_download_integrity: false, timeout:)
      rescue DownloadError => e
        error = CaskError.new("Download failed on Cask '#{cask}' with message: #{e.cause}")
        error.set_backtrace e.backtrace
        raise error
      end

      downloaded_path = cached_download
      quarantine(downloaded_path)
      self.verify_download_integrity(downloaded_path) if verify_download_integrity
      downloaded_path
    end

    sig { params(timeout: T.nilable(T.any(Float, Integer))).returns([T.nilable(Time), Integer]) }
    def time_file_size(timeout: nil)
      raise ArgumentError, "not supported for this download strategy" unless downloader.is_a?(CurlDownloadStrategy)

      T.cast(downloader, CurlDownloadStrategy).resolved_time_file_size(timeout:)
    end

    sig { returns(Pathname) }
    def basename
      downloader.basename
    end

    sig { params(other: T.anything).returns(T::Boolean) }
    def eql?(other)
      case other
      when Download
        super && staged_path_from_download_queue == other.staged_path_from_download_queue
      else
        false
      end
    end

    sig { override.returns(String) }
    def download_queue_name = "#{cask.token} (#{version})"

    sig { override.returns(String) }
    def download_queue_type = "Cask"

    sig { override.returns(String) }
    def download_name = cask.token

    private

    sig { override.returns(T.nilable(::URL)) }
    def determine_url
      url
    end

    sig { override.returns(Pathname) }
    def cache
      Cache.path
    end
  end

  require_relative "download/staging"
  require_relative "download/verification"
end
