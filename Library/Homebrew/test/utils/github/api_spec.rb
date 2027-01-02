# typed: strict
# frozen_string_literal: true

require "utils/github"

RSpec.describe GitHub::API do
  sig { params(stdout: String, success: T::Boolean).returns(SystemCommand::Result) }
  def command_result(stdout, success: true)
    instance_double(SystemCommand::Result, to_a: [stdout, "", instance_double(Process::Status, success?: success)])
  end

  sig { params(stdout: String).returns(SystemCommand::Result) }
  def curl_response(stdout)
    instance_double(SystemCommand::Result, stdout:, stderr: "",
                                           status: instance_double(Process::Status, success?: true))
  end

  describe "::github_cli_token" do
    it "uses the selected executable and timeout without printing lookup output" do
      expect(described_class).to receive(:system_command).with(
        Pathname("/trusted/bin/gh"), args: %w[auth token --hostname github.com],
        env: Utils::Path.formula_opt_bin_env("gh"), timeout: 10, print_stderr: false, debug: false, verbose: false
      ).and_return(instance_double(SystemCommand::Result,
                                   to_a: ["test-token\n", "", instance_double(Process::Status, success?: true)]))

      described_class.github_cli_token(executable: Pathname("/trusted/bin/gh"), timeout: 10)
    end

    it "looks up the token for the selected host" do
      expect(described_class).to receive(:system_command)
        .with("gh", hash_including(args: %w[auth token --hostname github.example.com]))
        .and_return(instance_double(SystemCommand::Result,
                                    to_a: ["test-token\n", "", instance_double(Process::Status, success?: true)]))

      described_class.github_cli_token(hostname: "github.example.com")
    end
  end

  describe "::keychain_username_password" do
    it "skips the credential helper when the keychain is unavailable" do
      allow(described_class).to receive(:keychain_available?).and_return(false)
      allow(described_class).to receive(:system_command).and_raise(Errno::EPIPE)

      expect(described_class.keychain_username_password).to be_nil
    end

    it "returns a GitHub token when the keychain is available" do
      token = "a" * 40
      allow(described_class).to receive(:keychain_available?).and_return(true)
      allow(described_class).to receive(:system_command).with(
        "git", args: ["credential-osxkeychain", "get"],
        input: ["protocol=https\n", "host=github.com\n"], print_stderr: false
      ).and_return(instance_double(SystemCommand::Result,
                                   to_a: ["username=test\npassword=#{token}\n", "",
                                          instance_double(Process::Status, success?: true)]))

      expect(described_class.keychain_username_password).to eq(token)
    end
  end

  describe "::credentials_type" do
    before do
      ENV.delete("HOMEBREW_GITHUB_API_TOKEN")
      allow(described_class).to receive(:system_command)
        .with("gh", any_args)
        .and_return(command_result("", success: false))
    end

    it "prefers the token from the environment" do
      ENV["HOMEBREW_GITHUB_API_TOKEN"] = "environment-token"

      expect(described_class.credentials_type).to eq(:env_token)
    end

    it "uses the GitHub CLI login without a token in the environment" do
      allow(described_class).to receive(:system_command)
        .with("gh", any_args)
        .and_return(command_result("cli-token\n"))

      expect(described_class.credentials_type).to eq(:github_cli_token)
    end

    it "falls back to a token in the keychain" do
      allow(described_class).to receive(:keychain_available?).and_return(true)
      allow(described_class).to receive(:system_command)
        .with("git", any_args)
        .and_return(command_result("username=alice\npassword=#{"a" * 40}\n"))

      expect(described_class.credentials_type).to eq(:keychain_username_password)
    end
  end

  describe "::open_graphql" do
    it "posts the query with its variables and returns the data" do
      allow(described_class).to receive(:open_rest).with(
        "https://api.github.com/graphql",
        scopes: ["user"], data: { query: "query", variables: { login: "alice" } }, request_method: :POST,
      ).and_return("data" => { "user" => "Alice" })

      expect(described_class.open_graphql("query", variables: { login: "alice" }, scopes: ["user"]))
        .to eq("user" => "Alice")
    end

    context "when the query fails" do
      before do
        allow(described_class).to receive(:open_rest)
          .and_return("errors" => [{ "message" => "first" }, { "message" => "second" }])
      end

      it "raises every error message" do
        expect { described_class.open_graphql("query") }.to raise_error(GitHub::API::Error, "first\nsecond")
      end

      it "returns the whole response when errors are tolerated" do
        expect(described_class.open_graphql("query", raise_errors: false))
          .to eq("errors" => [{ "message" => "first" }, { "message" => "second" }])
      end
    end
  end

  describe "::paginate_graphql" do
    sig { params(variables: T::Hash[Symbol, String], node: String, end_cursor: T.nilable(String)).void }
    def stub_page(variables, node, end_cursor: nil)
      allow(described_class).to receive(:open_rest)
        .with(anything, scopes: [], data: { query: "query", variables: }, request_method: :POST)
        .and_return("data" => { "nodes"    => [node],
                                "pageInfo" => { "hasNextPage" => !end_cursor.nil?, "endCursor" => end_cursor } })
    end

    it "requests each next page from the end cursor of the previous one" do
      stub_page({}, "first", end_cursor: "cursor")
      stub_page({ after: "cursor" }, "second")
      nodes = T.let([], T::Array[String])

      described_class.paginate_graphql("query") do |page|
        nodes.concat(page.fetch("nodes"))
        page.fetch("pageInfo")
      end

      expect(nodes).to eq(["first", "second"])
    end
  end

  describe "::paginate_rest" do
    it "retries a failed page before yielding it" do
      allow(described_class).to receive(:open_rest).and_invoke(
        ->(*, **) { raise GitHub::API::Error, "Server Error" }, ->(*, **) { ["first"] }, ->(*, **) { [] }
      )
      pages = T.let([], T::Array[[T::Array[String], Integer]])

      described_class.paginate_rest("https://api.github.com/example") { |result, page| pages << [result, page] }

      expect(pages).to eq([[["first"], 1]])
    end

    it "gives up on a page after three failed attempts", :aggregate_failures do
      expect(described_class).to receive(:open_rest).exactly(3).times.and_raise(GitHub::API::Error, "Server Error")

      expect { described_class.paginate_rest("https://api.github.com/example") { |result| result } }
        .to raise_error(GitHub::API::Error, "Server Error")
    end
  end

  it "returns an empty response without a request when the GitHub API is disabled" do
    ENV["HOMEBREW_NO_GITHUB_API"] = "1"

    expect(described_class.open_rest("https://api.github.com/example")).to eq({})
  end

  it "yields the parsed response to a block" do
    allow(described_class).to receive(:credentials).and_return(nil)
    allow(Utils::Curl).to receive(:curl_output).and_return(curl_response("{\"login\":\"alice\"}\n200"))

    expect(described_class.open_rest("https://api.github.com/example") { |json| json.fetch("login") }).to eq("alice")
  end

  it "raises an API error when the response is not JSON" do
    allow(described_class).to receive(:credentials).and_return(nil)
    allow(Utils::Curl).to receive(:curl_output).and_return(curl_response("<html>\n200"))

    expect { described_class.open_rest("https://api.github.com/example") }
      .to raise_error(GitHub::API::Error, /\AFailed to parse JSON response\n/)
  end

  it "raises an API error when the request data is nested too deeply for JSON" do
    allow(Utils::Curl).to receive(:curl_output).and_raise("The request must not be sent.")
    deeply_nested = 101.times.reduce("value") { |nested, _| [nested] }

    expect { described_class.open_rest("https://api.github.com/example", data: { key: deeply_nested }, authenticated: false) }
      .to raise_error(GitHub::API::Error, /\AFailed to parse JSON request:\nnesting of \d+ is too deep/)
  end

  context "without credentials that a request needs" do
    before do
      # The explanation is only printed once per process.
      memo = :@credentials_error_message
      described_class.remove_instance_variable(memo) if described_class.instance_variable_defined?(memo)
      ENV.delete("HOMEBREW_GITHUB_API_TOKEN")
      allow(described_class).to receive_messages(credentials: nil, github_cli_token: nil,
                                                 keychain_username_password: nil)
      allow(Utils::Curl).to receive(:curl_output) do |*args, **|
        File.write(args.fetch(args.index("--dump-header").to_i + 1),
                   "HTTP/2 404\r\nX-Accepted-OAuth-Scopes: repo\r\n")
        curl_response("{\"message\":\"Not Found\"}\n404")
      end
    end

    it "explains which scopes are missing" do
      expect { described_class.open_rest("https://api.github.com/example") }
        .to raise_error(GitHub::API::HTTPNotFoundError)
        .and output(/^Scopes required: repo\nScopes present:  none$/).to_stderr
    end
  end

  it "uploads a file as gzip data" do
    allow(described_class).to receive(:credentials).and_return(nil)
    curl_args = T.let([], T::Array[String])
    allow(Utils::Curl).to receive(:curl_output) do |*args, **|
      curl_args = args
      curl_response("{}\n201")
    end

    described_class.open_rest("https://uploads.github.com/example", data_binary_path: "/bottle.tar.gz")
    expect(curl_args.each_cons(2))
      .to include(["--data-binary", "@/bottle.tar.gz"], ["--header", "Content-Type: application/gzip"])
  end

  it "sends request data from a temporary file that it then removes", :aggregate_failures do
    allow(described_class).to receive(:credentials).and_return(nil)
    data_file = T.let(nil, T.nilable(String))
    expect(Utils::Curl).to receive(:curl_output) do |*args, **|
      expect(args.each_cons(2)).to include(["--request", "PATCH"])
      data_file = args.fetch(args.index("--data").to_i + 1).delete_prefix("@")
      expect(JSON.parse(File.read(data_file))).to eq({ "state" => "closed" })
      curl_response("{}\n200")
    end

    described_class.open_rest("https://api.github.com/example", data: { state: "closed" }, request_method: :PATCH)

    expect(Pathname(data_file.to_s)).not_to exist
  end

  it "sends credentials as a secret authorisation header", :aggregate_failures do
    allow(described_class).to receive(:credentials).and_return("a" * 40)
    expect(Utils::Curl).to receive(:curl_output) do |*args, secrets:, **|
      expect(args.each_cons(2)).to include(["--header", "Authorization: token #{"a" * 40}"])
      expect(secrets).to eq(["a" * 40])
      curl_response("{}\n200")
    end

    expect(described_class.open_rest("https://api.github.com/example")).to eq({})
  end

  it "optionally returns response headers for cursor pagination" do
    allow(described_class).to receive(:credentials).and_return(nil)
    allow(Utils::Curl).to receive(:curl_output) do |*args, **|
      File.write(args.fetch(args.index("--dump-header").to_i + 1),
                 "HTTP/2 200\r\nLink: <https://api.github.com/next>; rel=\"next\"\r\n")
      instance_double(SystemCommand::Result, stdout: "[]\n200",
                                             status: instance_double(Process::Status, success?: true))
    end

    expect(described_class.open_rest("https://api.github.com/example", return_headers: true))
      .to match([[], include('Link: <https://api.github.com/next>; rel="next"')])
  end

  it "requests compressed responses" do
    allow(described_class).to receive(:credentials).and_return(nil)
    curl_args = T.let([], T::Array[String])
    allow(Utils::Curl).to receive(:curl_output) do |*args, **|
      curl_args = args
      instance_double(SystemCommand::Result, stdout: "{}\n200",
                                             status: instance_double(Process::Status, success?: true))
    end

    described_class.open_rest("https://api.github.com/example")
    expect(curl_args).to include("--compressed")
  end

  it "omits credentials from unauthenticated requests", :aggregate_failures do
    allow(described_class).to receive(:credentials).and_return("a" * 40)
    expect(Utils::Curl).to receive(:curl_output) do |*args, secrets:, **|
      expect(args).not_to include(a_string_starting_with("Authorization:"))
      expect(secrets).to be_empty
      instance_double(SystemCommand::Result, stdout: "{}\n200",
                                             status: instance_double(Process::Status, success?: true))
    end

    expect(described_class.open_rest("https://api.github.com/example", authenticated: false)).to eq({})
  end

  it "reports request data that cannot be generated as JSON" do
    allow(described_class).to receive(:credentials).and_return(nil)

    expect { described_class.open_rest("https://api.github.com/example", data: { ratio: Float::NAN }) }
      .to raise_error(GitHub::API::Error, /\AFailed to parse JSON request:/)
  end

  it "recognises secondary limits and honours Retry-After on primary limits" do
    allow(Time).to receive(:now).and_return(Time.at(1000))
    limits = [
      ["403", "retry-after: 120\r\n", "You have exceeded a secondary rate limit."],
      ["403", "", "You have exceeded a secondary rate limit."],
      ["429", "x-ratelimit-remaining: 0\r\nx-ratelimit-reset: 1120\r\n" \
              "x-ratelimit-resource: core\r\nx-ratelimit-limit: 5000\r\nretry-after: 180\r\n", "Rate limit exceeded"],
    ].map do |status, headers, message|
      described_class.raise_error({ message: }.to_json, "", status, headers, [])
    rescue GitHub::API::RateLimitExceededError => e
      e.reset
    end

    expect(limits).to eq([1120, 1060, 1180])
  end

  describe "::raise_error" do
    sig { params(message: String, http_code: String, scopes: T::Array[String]).void }
    def raise_error_for(message, http_code, scopes: [])
      described_class.raise_error({ message: }.to_json, "", http_code, "", scopes)
    end

    before do
      allow(described_class).to receive(:credentials_type).and_return(:env_token)
    end

    test_each_hash({
      github_cli_token:           /^Your GitHub CLI login session may be invalid\.$/,
      keychain_username_password: /^The GitHub credentials in the macOS keychain may be invalid\.$/,
    }) do |credentials_type, advice|
      it "explains how to replace rejected #{credentials_type} credentials" do
        allow(described_class).to receive(:credentials_type).and_return(credentials_type)

        expect { raise_error_for("Bad credentials", "401") }
          .to raise_error(GitHub::API::AuthenticationFailedError, advice)
      end
    end

    it "treats a forbidden request that is not rate limited as an authentication failure" do
      expect { raise_error_for("Forbidden", "403") }
        .to raise_error(GitHub::API::AuthenticationFailedError, /\AGitHub API Error: Forbidden$/)
    end

    it "asks for credentials when a request needing scopes finds nothing without them" do
      allow(described_class).to receive(:credentials_type).and_return(:none)

      expect { raise_error_for("Not Found", "404", scopes: ["repo"]) }
        .to raise_error(GitHub::API::MissingAuthenticationError, /\ANo GitHub credentials found/)
    end

    it "reports that nothing was found to requests with credentials" do
      expect { raise_error_for("Not Found", "404", scopes: ["repo"]) }
        .to raise_error(GitHub::API::HTTPNotFoundError)
    end

    it "recognises an empty Git repository" do
      expect { raise_error_for("Git Repository is empty.", "409") }
        .to raise_error(GitHub::API::GitRepositoryIsEmptyError)
    end

    it "raises GitHub's message for other conflicts" do
      expect { raise_error_for("Conflict", "409") }.to raise_error(GitHub::API::Error, "Conflict")
    end

    it "lists the errors of a failed validation" do
      response = { message: "Validation Failed", errors: ["Head sha can't be blank"] }.to_json

      expect { described_class.raise_error(response, "", "422", "", []) }
        .to raise_error(GitHub::API::ValidationFailedError, 'Validation Failed: ["Head sha can\'t be blank"]')
    end

    it "raises GitHub's message for other failures" do
      expect { raise_error_for("Server Error", "500") }.to raise_error(GitHub::API::Error, "Server Error")
    end

    it "reports curl's errors when the response is not JSON" do
      expect { described_class.raise_error("<html>", "curl: (6) Could not resolve host", "000", "", []) }
        .to raise_error(GitHub::API::Error, "curl failed! curl: (6) Could not resolve host")
    end
  end

  describe "::sleep_for_rate_limit" do
    it "sleeps for at least 1 second even if the rate limit has already reset" do
      exception = GitHub::API::RateLimitExceededError.new(
        "API rate limit exceeded", reset: Time.now.to_i - 10, resource: "core", limit: 5000
      )
      expect(described_class).to receive(:sleep).with(1)
      described_class.sleep_for_rate_limit(exception)
    end
  end
end
