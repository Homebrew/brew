# typed: strict
# frozen_string_literal: true

require "tmpdir"
require "checksum"
require "utils/timer"

module Utils
  # Optional transport for large, checksummed HTTP downloads.
  module Aria2
    MINIMUM_SIZE = 33_554_432 # 32 MiB
    CONNECTIONS = 4

    # The download queue already runs transfers concurrently. Bound the number
    # of extra connections independently of its worker count.
    @transfer_lock = T.let(Mutex.new, Thread::Mutex)

    sig {
      params(
        url:          String,
        resolved_url: String,
        to:           Pathname,
        size:         Integer,
        checksum:     Checksum,
        deadline:     T.nilable(Time),
      ).returns(T::Boolean)
    }
    def self.download?(url, resolved_url, to:, size:, checksum:, deadline:)
      return false if size < MINIMUM_SIZE || to.exist? || to.symlink?
      return false if Homebrew::EnvConfig.no_aria2? || curl_required?
      return false unless [url, resolved_url].all? { |value| public_http_url?(value) }

      aria2 = Utils::Shell.which("aria2c", ORIGINAL_PATHS)
      return false if aria2.nil? || !@transfer_lock.try_lock

      begin
        to.dirname.mkpath
        Dir.mktmpdir("aria2-", to.dirname.to_s) do |directory|
          # aria2 writes ranges out of order. Keep its file and control file
          # away from the cache and curl's contiguous resume file.
          file = Pathname(directory)/"download"
          result = SystemCommand.run(
            aria2,
            args:         [
              "--no-conf", "--no-netrc", "--quiet", "--follow-torrent=false", "--follow-metalink=false",
              "--check-certificate=true", "--remote-time=true", "--file-allocation=none",
              "--max-tries=1", "--connect-timeout=10", "--timeout=15",
              "--user-agent=#{HOMEBREW_USER_AGENT_CURL}", "--header=Accept: */*", "--header=Accept-Language: en",
              "--split=#{CONNECTIONS}", "--max-connection-per-server=#{CONNECTIONS}", "--min-split-size=8M",
              "--checksum=sha-256=#{checksum.hexdigest}", "--dir=#{directory}", "--out=#{file.basename}",
              "--", resolved_url
            ],
            print_stderr: false,
            timeout:      Utils::Timer.remaining!(deadline),
          )
          return false if !result.success? || file.symlink? || !file.file? || file.size != size

          file.rename(to.to_s)
        end
      rescue SystemCallError
        return false
      ensure
        @transfer_lock.unlock
      end
      true
    end

    sig { returns(T::Boolean) }
    def self.curl_required?
      # aria2 cannot enforce curl's redirect restrictions, proxy matching or
      # trust configuration.
      Homebrew::EnvConfig.no_insecure_redirect? || Homebrew::EnvConfig.curlrc.present? ||
        Homebrew::EnvConfig.curl_path.present? || Homebrew::EnvConfig.force_brewed_curl? ||
        Homebrew::EnvConfig.curl_verbose? || ENV.any? do |key, value|
          next false if value.blank?

          key.match?(/\A(?:https?_proxy|all_proxy|no_proxy|ssl_cert_(?:dir|file)|curl_ca_bundle)\z/i)
        end
    end
    private_class_method :curl_required?

    sig { params(value: String).returns(T::Boolean) }
    def self.public_http_url?(value)
      uri = URI.parse(value)
      uri.is_a?(URI::HTTP) && uri.host.present? && uri.userinfo.nil? && uri.query.nil? &&
        value.exclude?(EnvSensitive::DEFERRED_PLACEHOLDER_PREFIX)
    rescue URI::InvalidURIError
      false
    end
    private_class_method :public_http_url?
  end
end
