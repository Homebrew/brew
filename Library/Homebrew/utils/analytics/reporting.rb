# typed: strict
# frozen_string_literal: true

module Utils
  module Analytics
    sig {
      params(measurement: Symbol,
             tags:        T::Hash[Symbol, T.any(T::Boolean, String)],
             fields:      T::Hash[Symbol, T.any(T::Boolean, String)],
             batches:     T.nilable(T::Array[String])).void
    }
    def self.report_influx(measurement, tags, fields, batches: nil)
      return if not_this_run? || disabled?

      # Tags are always implicitly strings and must have low cardinality.
      tags_string = tags.map do |k, v|
        escaped_value = v.to_s.gsub(/[ ,=]/) { |char| "\\#{char}" }
        "#{k}=#{escaped_value}"
      end.join(",")

      # Fields need explicitly wrapped with quotes and can have high cardinality.
      fields_string = fields.compact
                            .map { |k, v| %Q(#{k}="#{v}") }
                            .join(",")

      # InfluxDB merges points with the same tags and timestamp, even from different users. Randomise
      # the nanoseconds to keep events apart without recording exactly when they happened.
      nanoseconds_per_second = 1_000_000_000
      timestamp = (Time.now.to_i * nanoseconds_per_second) + Random.rand(nanoseconds_per_second)
      line = "#{measurement},#{tags_string} #{fields_string} #{timestamp}"
      if batches.nil?
        write_influx(line)
      elsif (body = batches.last) && body.bytesize + 1 + line.bytesize <= INFLUX_MAX_BATCH_BYTES
        body << "\n" << line
      else
        batches << line
      end
    end

    sig { params(body: String).void }
    def self.write_influx(body)
      args = [
        "--max-time", "3",
        "--header", "Content-Type: text/plain; charset=utf-8",
        "--header", "Accept: application/json",
        "--data-binary", body
      ]

      url = "#{influx_host}/api/v2/write?bucket=#{INFLUX_BUCKET}&precision=ns"
      deferred_curl(url, args)
    end

    sig { returns(String) }
    def self.influx_host
      return INFLUX_HOST if ENV["HOMEBREW_INFLUXDB_DEV_HOST"].blank?

      INFLUX_HOST.sub("://", "://dev.")
    end

    # Always debug requests sent to the dev host so its responses are visible.
    sig { returns(T::Boolean) }
    def self.debug_reporting?
      ENV["HOMEBREW_ANALYTICS_DEBUG"].present? || ENV["HOMEBREW_INFLUXDB_DEV_HOST"].present?
    end

    sig { params(url: String, args: T::Array[String]).void }
    def self.deferred_curl(url, args)
      require "utils/curl"

      curl = Utils::Curl.curl_executable
      if debug_reporting?
        # Keep the response and curl's error message so a failure shows why.
        failure_args = if Utils::Curl.curl_supports_fail_with_body?
          Utils::Curl.curl_fail_with_body_args
        else
          # Older curls drop the response with `--fail`, so turn off a curlrc `--fail` and print the status
          # after the response instead.
          ["--no-fail", *Utils::Curl.curl_http_code_write_out_args(prefix: "\nHTTP status: ", suffix: "\n")]
        end
        args = Utils::Curl.curl_args(*args, "--silent", *failure_args, show_output: true)
        puts "#{curl} #{args.join(" ")} \"#{url}\""
        puts Utils.safe_popen_read(curl, *args, url, err: :out)
      else
        args = Utils::Curl.curl_args(*args, "--silent", "--output", File::NULL, show_error: false)
        pid = spawn curl, *args, url, out: File::NULL, err: File::NULL
        Process.detach(pid)
      end
    rescue => e
      odebug "Failed to send analytics: #{e}", always_display: debug_reporting?
    end

    sig { params(value: String, wsl: T::Boolean).returns(String) }
    def self.with_wsl_suffix_if_needed(value, wsl: OS.wsl?)
      return value if !wsl || value.end_with?(WSL_SUFFIX)

      "#{value}#{WSL_SUFFIX}"
    end

    sig { returns(T::Hash[Symbol, T.any(T::Boolean, String)]) }
    def self.default_package_tags
      cache[:default_package_tags] ||= begin
        # Only display default prefixes to reduce cardinality and improve privacy
        prefix = Homebrew.default_prefix? ? HOMEBREW_PREFIX.to_s : "custom-prefix"

        # Tags are always strings and must have low cardinality.
        {
          ci:             ENV["CI"].present?,
          prefix:,
          default_prefix: Homebrew.default_prefix?,
          developer:      Homebrew::EnvConfig.developer?,
          devcmdrun:      Homebrew::EnvConfig.devcmdrun?,
          arch:           HOMEBREW_PHYSICAL_PROCESSOR,
          cpu_family:     Hardware::CPU.family.to_s,
          os:             with_wsl_suffix_if_needed(HOMEBREW_SYSTEM),
        }
      end
    end

    # remove os_version starting with " or number
    # remove macOS patch release
    sig { returns(T::Hash[Symbol, String]) }
    def self.default_package_fields
      cache[:default_package_fields] ||= begin
        version = if (numeric_version = HOMEBREW_VERSION[/^[\d.]+/])
          suffix = "-dev" if HOMEBREW_VERSION.include?("-")
          numeric_version + suffix.to_s
        else
          ">=4.1.22"
        end

        # Only include OS versions with an actual name.
        os_name_and_version = if (os_version = OS_VERSION.presence) && os_version.downcase.match?(/^[a-z]/)
          with_wsl_suffix_if_needed(os_version)
        end

        {
          version:,
          os_name_and_version:,
        }
      end
    end
  end
end
