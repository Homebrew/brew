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

    context "when the keychain is available" do
      sig { returns(String) }
      let(:token) { "a" * 40 }

      before do
        allow(described_class).to receive(:keychain_available?).and_return(true)
        allow(described_class).to receive(:system_command).with(
          "git", args: ["credential-osxkeychain", "get"],
          input: ["protocol=https\n", "host=github.com\n"], print_stderr: false
        ).and_return(instance_double(SystemCommand::Result,
                                     to_a: ["username=test\npassword=#{token}\n", "",
                                            instance_double(Process::Status, success?: true)]))
      end

      it "returns a GitHub token" do
        expect(described_class.keychain_username_password).to eq(token)
      end
    end
  end

  context "for cursor pagination" do
    before do
      allow(described_class).to receive(:credentials).and_return(nil)
      allow(Utils::Curl).to receive(:curl_output) do |*args, **|
        File.write(args.fetch(args.index("--dump-header").to_i + 1),
                   "HTTP/2 200\r\nLink: <https://api.github.com/next>; rel=\"next\"\r\n")
        instance_double(SystemCommand::Result, stdout: "[]\n200",
                                               status: instance_double(Process::Status, success?: true))
      end
    end

    it "optionally returns response headers" do
      expect(described_class.open_rest("https://api.github.com/example", return_headers: true))
        .to match([[], include('Link: <https://api.github.com/next>; rel="next"')])
    end
  end

  context "with an unauthenticated REST request" do
    sig { returns(T::Array[String]) }
    let(:curl_args) { [] }

    before do
      allow(described_class).to receive(:credentials).and_return(nil)
      allow(Utils::Curl).to receive(:curl_output) do |*args, **|
        curl_args.replace(args)
        instance_double(SystemCommand::Result, stdout: "{}\n200",
                                               status: instance_double(Process::Status, success?: true))
      end
    end

    it "requests compressed responses" do
      described_class.open_rest("https://api.github.com/example")
      expect(curl_args).to include("--compressed")
    end
  end

  context "with an unauthenticated request" do
    before { allow(described_class).to receive(:credentials).and_return("a" * 40) }

    sig { returns(SystemCommand::Result) }
    let(:response) do
      instance_double(SystemCommand::Result, stdout: "{}\n200",
                                             status: instance_double(Process::Status, success?: true))
    end

    it "omits credentials", :aggregate_failures do
      expect(Utils::Curl).to receive(:curl_output) do |*args, secrets:, **|
        expect([args.grep(/^Authorization:/), secrets]).to all(be_empty)
        response
      end
      expect(described_class.open_rest("https://api.github.com/example", authenticated: false)).to eq({})
    end
  end

  test_each([
    ["403", "retry-after: 120\r\n", "You have exceeded a secondary rate limit.", 1120],
    ["403", "", "You have exceeded a secondary rate limit.", 1060],
    ["429", "x-ratelimit-remaining: 0\r\nx-ratelimit-reset: 1120\r\n" \
            "x-ratelimit-resource: core\r\nx-ratelimit-limit: 5000\r\nretry-after: 180\r\n",
     "Rate limit exceeded", 1180],
  ]) do |status, headers, message, reset|
    it "recognises secondary limits on HTTP #{status} and retries at #{reset}" do
      allow(Time).to receive(:now).and_return(Time.at(1000))
      expect { described_class.raise_error({ message: }.to_json, "", status, headers, []) }
        .to raise_error(an_instance_of(GitHub::API::RateLimitExceededError).and(have_attributes(reset:)))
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
