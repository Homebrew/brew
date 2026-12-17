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
        if conditional && target.exist? && !target.empty?
          if use_etag && etag_path.exist? && !etag_path.empty? &&
             etag_url_path.exist? && etag_url_path.read == url
            args.prepend("--etag-compare", etag_path.to_s)
          elsif !HOMEBREW_CURL_SUPPORTS_ETAGS && url == primary_url
            args.prepend("--time-cond", target.to_s)
          end
        end
        args.prepend("--etag-save", new_etag_path.to_s) if use_etag
        if insecure_download
          opoo DevelopmentTools.insecure_download_warning(endpoint)
          args.append("--insecure")
        end
        return false if skip_download

        FileUtils.rm_f([new_target, new_etag_path])
        ohai "Downloading #{url}" if $stdout.tty? && !Context.current.quiet?
        # Disable retries here, we handle them ourselves below.
        result = Utils::Curl.curl_download(*args, url, to: new_target, retries: 0, show_error: false,
                                          print_stdout: false)
        if new_target.exist?
          FileUtils.rm_f([etag_path, etag_url_path])
          FileUtils.mv(new_target, target)
        end
        if use_etag && new_etag_path.exist? && !new_etag_path.empty?
          FileUtils.mv(new_etag_path, etag_path)
          File.write(etag_url_path, url)
        elsif etag_path.exist? && result&.stdout != "304"
          FileUtils.rm_f([etag_path, etag_url_path])
        end
      rescue ErrorDuringExecution => e
        raise if e.exitstatus != 56
        raise if args.exclude?("--etag-compare") && args.exclude?("--time-cond")

        return download_json_api_file(url, target, endpoint:, primary_url:, insecure_download:, conditional: false)
      ensure
        FileUtils.rm_f([new_target, new_etag_path]) unless skip_download
      end

      true
    end
    private_class_method :download_json_api_file
  end
end
