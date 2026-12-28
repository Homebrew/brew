# typed: strict
# frozen_string_literal: true

require "utils/github"

RSpec.describe GitHub::API do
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
