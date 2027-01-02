# typed: strict
# frozen_string_literal: true

module GitHub
  module API
    sig {
      params(
        url:              T.any(String, URI::Generic),
        data:             T.nilable(T::Hash[Symbol, T.untyped]),
        data_binary_path: T.nilable(String),
        request_method:   T.nilable(Symbol),
        scopes:           T::Array[String],
        parse_json:       T::Boolean,
        return_headers:   T::Boolean,
        authenticated:    T::Boolean,
        block:            T.nilable(T.proc.params(data: T::Hash[String, T.untyped]).returns(T.untyped)),
      ).returns(T.untyped)
    }
    def self.open_rest(url, data: nil, data_binary_path: nil, request_method: nil,
                       scopes: [].freeze, parse_json: true, return_headers: false, authenticated: true, &block)
      # This is a no-op if the user is opting out of using the GitHub API.
      if Homebrew::EnvConfig.no_github_api?
        return yield({}) if block_given?

        return {}
      end

      require "utils/curl"
      args = ["--compressed", "--header", "Accept: application/vnd.github+json",
              *Utils::Curl.curl_http_code_write_out_args(prefix: "\n")]

      if authenticated
        token = credentials
        args += credentials_curl_args
      end
      args += ["--header", "X-GitHub-Api-Version:2022-11-28"]

      require "tempfile"
      data_tmpfile = nil
      if data
        begin
          data = JSON.pretty_generate data
          data_tmpfile = Tempfile.new("github_api_post", HOMEBREW_TEMP)
        rescue JSON::ParserError, JSON::GeneratorError => e
          raise Error, "Failed to parse JSON request:\n#{e.message}\n#{data}", e.backtrace
        end
      end

      if data_binary_path.present?
        args += ["--data-binary", "@#{data_binary_path}"]
        args += ["--header", "Content-Type: application/gzip"]
      end

      headers_tmpfile = Tempfile.create("github_api_headers", HOMEBREW_TEMP)
      begin
        if data_tmpfile
          data_tmpfile.write data
          data_tmpfile.close
          args += ["--data", "@#{data_tmpfile.path}"]

          args += ["--request", request_method.to_s] if request_method
        end

        args += ["--dump-header", headers_tmpfile.path]

        require "utils/curl"
        result = Utils::Curl.curl_output("--location", url.to_s, *args, secrets: [token].compact)
        output, _, http_code = result.stdout.rpartition("\n")
        output, _, http_code = output.rpartition("\n") if http_code == "000"
        headers = headers_tmpfile.read
      ensure
        if data_tmpfile
          data_tmpfile.close
          data_tmpfile.unlink
        end
        headers_tmpfile.close
        File.unlink(headers_tmpfile.path)
      end

      rest_response(result, output, http_code, headers, scopes, parse_json:, return_headers:, &block)
    end

    sig {
      params(result: SystemCommand::Result, output: String, http_code: String, headers: String,
             scopes: T::Array[String], parse_json: T::Boolean, return_headers: T::Boolean,
             _block: T.nilable(T.proc.params(data: T::Hash[String, T.untyped]).returns(T.untyped)))
        .returns(T.untyped)
    }
    private_class_method def self.rest_response(result, output, http_code, headers, scopes, parse_json:,
                                                return_headers:, &_block)
      if !http_code.start_with?("2") || !result.status.success?
        raise_error(output, result.stderr, http_code, headers, scopes)
      end

      return if http_code == "204" # No Content

      output = JSON.parse output if parse_json
      if return_headers
        [output, headers]
      elsif block_given?
        yield output
      else
        output
      end
    rescue JSON::ParserError => e
      raise Error, "Failed to parse JSON response\n#{e.message}", e.backtrace
    end

    sig { params(user: String, repo: String, branch: String).returns(T::Hash[String, T.untyped]) }
    def self.commit(user, repo, branch: "main")
      open_rest("#{API_URL}/repos/#{user}/#{repo}/commits/#{URI.encode_uri_component(branch)}", request_method: :GET)
    end

    sig {
      params(
        url:                     T.any(String, URI::Generic),
        additional_query_params: T.nilable(String),
        per_page:                Integer,
        scopes:                  T::Array[String],
        _block:                  T.proc
                                  .params(result: T.untyped, page: Integer)
                                  .returns(T.untyped),
      ).void
    }
    def self.paginate_rest(url, additional_query_params: nil, per_page: 100, scopes: [].freeze, &_block)
      (1..API_MAX_PAGES).each do |page|
        retry_count = 1
        result = begin
          API.open_rest("#{url}?per_page=#{per_page}&page=#{page}&#{additional_query_params}", scopes:)
        rescue Error
          if retry_count < PAGINATE_RETRY_COUNT
            retry_count += 1
            retry
          end

          raise
        end
        break if result.blank?

        yield(result, page)
      end
    end
  end
end
