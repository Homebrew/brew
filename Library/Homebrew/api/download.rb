# typed: strict
# frozen_string_literal: true

module Homebrew
  module API
    sig {
      params(url: String, target: Pathname, endpoint: String, primary_url: String, insecure_download: T::Boolean,
             skip_download: T::Boolean, conditional: T::Boolean).returns(T::Boolean)
    }
    def self.download_json_api_file(url, target, endpoint:, primary_url:, insecure_download:, skip_download: false,
                                    conditional: true)
      require "utils/curl"
      args = [
        "--compressed",
        "--speed-limit", ENV.fetch("HOMEBREW_CURL_SPEED_LIMIT"),
        "--speed-time", ENV.fetch("HOMEBREW_CURL_SPEED_TIME"),
        *Utils::Curl.curl_http_code_write_out_args
      ]

      etag_path = Pathname("#{target}.etag")
      etag_url_path = Pathname("#{etag_path}.url")
      new_etag_path = Pathname("#{target}.etag.new")
      new_target = Pathname("#{target}.new")

      begin
        # Keep conditional requests in sync with utils/api.sh and cmd/update.sh.
        use_etag = HOMEBREW_CURL_SUPPORTS_ETAGS && url == primary_url
        args.prepend(*conditional_download_args(target, url, etag_path, etag_url_path, primary_url)) if conditional
        args.prepend("--etag-save", new_etag_path.to_s) if use_etag
        if insecure_download
          opoo DevelopmentTools.insecure_download_warning(endpoint)
          args.append("--insecure")
        end
        return false if skip_download

        download_and_update_etag(url, target, args, etag_path:, etag_url_path:, new_target:, new_etag_path:,
                                 use_etag:)
      rescue ErrorDuringExecution => e
        raise if e.exitstatus != 56
        raise unless args.intersect?(%w[--etag-compare --time-cond])

        return download_json_api_file(url, target, endpoint:, primary_url:, insecure_download:, conditional: false)
      ensure
        FileUtils.rm_f([new_target, new_etag_path]) unless skip_download
      end

      true
    end
    private_class_method :download_json_api_file

    sig {
      params(url: String, target: Pathname, args: T::Array[String], etag_path: Pathname, etag_url_path: Pathname,
             new_target: Pathname, new_etag_path: Pathname, use_etag: T::Boolean)
        .void
    }
    private_class_method def self.download_and_update_etag(url, target, args, etag_path:, etag_url_path:,
                                                           new_target:, new_etag_path:, use_etag:)
      FileUtils.rm_f([new_target, new_etag_path])
      ohai "Downloading #{url}" if $stdout.tty? && !Context.current.quiet?
      # Disable retries here, we handle them ourselves below.
      result = Utils::Curl.curl_download(*args, url, to: new_target, retries: 0, show_error: false,
                                        print_stdout: false)
      if new_target.exist?
        FileUtils.rm_f([etag_path, etag_url_path])
        FileUtils.mv(new_target, target)
      end
      if use_etag && new_etag_path.size?
        FileUtils.mv(new_etag_path, etag_path)
        File.write(etag_url_path, url)
      elsif etag_path.exist? && result&.stdout != "304"
        FileUtils.rm_f([etag_path, etag_url_path])
      end
    end

    sig {
      params(target: Pathname, url: String, etag_path: Pathname, etag_url_path: Pathname,
             primary_url: String).returns(T::Array[String])
    }
    def self.conditional_download_args(target, url, etag_path, etag_url_path, primary_url)
      return [] if !target.size? || url != primary_url
      return ["--time-cond", target.to_s] unless HOMEBREW_CURL_SUPPORTS_ETAGS
      return [] if !etag_path.size? || !etag_url_path.exist? || etag_url_path.read != url

      ["--etag-compare", etag_path.to_s]
    end
    private_class_method :conditional_download_args
  end
end
