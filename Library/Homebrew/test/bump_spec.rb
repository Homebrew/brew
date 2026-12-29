# typed: strict
# frozen_string_literal: true

require "bump"

RSpec.describe Homebrew::Bump do
  describe "::redacted_url" do
    it "masks env-token credentials embedded in a push URL" do
      allow(GitHub::API).to receive(:credentials).and_return("ghp_secrettoken")
      expect(described_class.redacted_url(
               "https://x-access-token:ghp_secrettoken@github.com/Homebrew/homebrew-core",
             ))
        .to eq("https://x-access-token:******@github.com/Homebrew/homebrew-core")
    end

    it "leaves a credential-free URL unchanged" do
      allow(GitHub::API).to receive(:credentials).and_return(nil)
      expect(described_class.redacted_url("https://github.com/Homebrew/homebrew-core"))
        .to eq("https://github.com/Homebrew/homebrew-core")
    end
  end

  describe "::check_not_autobumped!" do
    it "explains how to submit a manual update" do
      tap = instance_double(Tap, allow_bump?: false)
      expect { described_class.check_not_autobumped!(tap, "foo", type: "formula") }
        .to raise_error(SystemExit).and output(/for foo automatically\.\n.*choose a formula excluded/).to_stderr
    end
  end

  context "with a third-party tap" do
    sig { returns(Tap) }
    subject(:tap) { Tap.fetch("user", "repo") }

    sig { returns(Pathname) }
    let(:bumps) { mktmpdir/"bumps.json" }

    before do
      (tap.path/"Formula").mkpath
      (tap.path/"Formula/foo.rb").write "class Foo < Formula\n  url \"https://brew.sh/foo-1.0.tar.gz\"\nend\n"
      event = mktmpdir/"event.json"
      event.write "{}"
      ENV["GITHUB_EVENT_PATH"] = event.to_s
      ENV["GITHUB_OUTPUT"] = (mktmpdir/"output").to_s
      ENV["GITHUB_SHA"] = "deadbeef"
    end

    after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"user" }

    describe "::create_pr" do
      sig { returns(T::Array[Object]) }
      subject(:shallow_fetch) do
        (tap.path/".git/shallow").write ""
        SystemCommand.run!("git", args:  ["remote", "set-url", "--push", "origin", "git@github.com:fork/repo"],
                                  chdir: tap.path)
        ["git", any_args, "fetch", "--unshallow", "origin"]
      end

      sig { returns(Homebrew::Bump::BumpInfo) }
      let(:info) do
        Homebrew::Bump::BumpInfo.new(package_tap: tap, branch_name: "bump-foo", pr_title: "foo",
                                     pr_message: "", commits: [])
      end

      before do
        ENV["HOMEBREW_GITHUB_API_TOKEN"] = "test-bump-token"
        allow(described_class).to receive(:system_command!)
        SystemCommand.run!("git", args: ["init", "-q", tap.path])
        SystemCommand.run!("git", args: ["remote", "add", "origin", tap.default_remote], chdir: tap.path)
        allow(tap.git_repository).to receive(:origin_branch_name).and_return("main")
        allow(SystemCommand).to receive(:safe_system)
        allow(GitHub).to receive_messages(
          create_fork:         { "clone_url" => tap.default_remote.sub("/user/", "/fork/"),
                                 "full_name" => "fork/homebrew-repo",
                                 "owner"     => { "login" => "fork" } },
          fork_exists?:        true,
          create_pull_request: {},
        )
      end

      sig { params(args: T::Array[String], url: String, action: String).returns(String) }
      def credentials(args, url, action)
        options = args.take_while { |arg| arg != action }
        options.unshift("-c", "credential.helper=") if action == "fetch"
        SystemCommand.run(
          "git", args: [*options, "credential", "fill"], input: "url=#{url}\n\n",
          env: { "GIT_TERMINAL_PROMPT" => "0" }, print_stderr: false, must_succeed: action == "push"
        ).stdout
      end

      sig { params(no_fork: T::Boolean).returns(T::Array[String]) }
      def push_args(no_fork:)
        args = T.let([], T::Array[String])
        allow(described_class).to receive(:system_command!) { |_, **options| args.concat(options.fetch(:args)) }
        described_class.create_pr(info, no_fork:)
        args
      end

      test_each(%w[origin fork]) do |remote|
        it "pushes to the #{remote} without exposing the environment token" do
          no_fork = remote == "origin"
          url = no_fork ? tap.default_remote : "https://github.com/fork/homebrew-repo"
          args = push_args(no_fork:)
          expect([args.last(4), args.join(" ").include?("test-bump-token")])
            .to eq([["push", "--set-upstream", url, "bump-foo:bump-foo"], false])
        end

        it "uses the environment token to push to the #{remote} over HTTPS" do
          no_fork = remote == "origin"
          url = no_fork ? tap.default_remote : "https://github.com/fork/homebrew-repo"
          expect(credentials(push_args(no_fork:), url, "push").lines(chomp: true))
            .to include("username=x-access-token", "password=test-bump-token")
        end
      end

      it "rejects a push URL containing the API token before checkout", :aggregate_failures do
        allow(Utils).to receive(:popen_read).and_call_original
        allow(Utils).to receive(:popen_read).with("git", "remote", "get-url", "--push", "origin")
                                            .and_return("https://user:test-bump-token@github.com/user/homebrew-repo")
        expect(SystemCommand).not_to receive(:safe_system).with("git", "checkout", any_args)
        expect { described_class.create_pr(info, no_fork: true) }.to raise_error(ArgumentError, /push URL/)
      end

      it "uses the origin credentials for a shallow fetch with an SSH push URL", :aggregate_failures do
        expect(SystemCommand).to receive(:safe_system).with(*shallow_fetch) do |_, *args|
          expect(credentials(args, tap.default_remote, "fetch")).to include("password=test-bump-token")
          expect(credentials(args, "https://github.com/other/repo", "fetch")).not_to include("password=")
        end
        described_class.create_pr(info, no_fork: true)
      end

      it "checks for an SSH remote without printing the Git configuration" do
        SystemCommand.run!("git", args:  ["remote", "set-url", "origin", "git@github.com:user/homebrew-repo"],
                                  chdir: tap.path)
        allow(GitHub).to receive(:create_fork)
          .and_return({ "ssh_url" => "git@github.com:fork/homebrew-repo", "full_name" => "fork/homebrew-repo",
                        "owner" => { "login" => "fork" } })

        expect { described_class.create_pr(info) }.not_to output(/remote\.origin\.url/).to_stdout_from_any_process
      end

      it "waits for a fork that has another name than the tap" do
        allow(GitHub).to receive(:create_fork)
          .and_return({ "clone_url" => "https://github.com/fork/renamed", "full_name" => "fork/renamed",
                        "owner" => { "login" => "fork" } })

        allow(GitHub).to receive(:fork_exists?).with("fork/renamed", org: nil).and_return(false, true)
        expect(described_class).to receive(:sleep).with(1).once
        described_class.create_pr(info)
      end
    end

    it "prepares bumps for every formula in the tap" do
      expect(described_class).to receive(:system)
        .with(HOMEBREW_BREW_FILE, "bump", "--formulae", "--bump-synced", start_with("--write-pr-to="),
              "--tap=user/repo")
        .and_return(true)
      described_class.prepare_prs((mktmpdir/"bumps.json").to_s, tap)
    end

    it "accepts a prepared bump for any formula in the tap" do
      bumps.write JSON.generate(foo: { base: "deadbeef", version: "1.1", formulae: { foo: "" } })
      allow(tap).to receive(:git_head).and_return("deadbeef")
      expect(GitHub::API).to receive(:open_rest).with(having_attributes(query: "head=user%3Abump-foo-1.1&state=all"))
                                                .and_return([{}])
      described_class.commit_prepared_pr(bumps.to_s, "foo", tap)
    end

    context "for the new version" do
      before do
        formula = tap.path/"Formula/foo.rb"
        tap.alias_dir.mkpath
        FileUtils.ln_s formula, tap.alias_dir/"foo@1"
        File.write ENV.fetch("GITHUB_EVENT_PATH"), JSON.generate(inputs: { formulae: "user/repo/foo@1" })
        bumps.write JSON.generate(foo: { base: "deadbeef", version: "2.0",
                                         formulae: { foo: formula.read.sub("1.0", "2.0") } })
        allow(tap).to receive(:git_head).and_return("deadbeef")
        allow(GitHub::API).to receive(:open_rest).and_return([])
      end

      it "accepts a requested alias in the tap and renames it" do
        allow(SystemCommand).to receive(:safe_system)
        described_class.commit_prepared_pr(bumps.to_s, "foo", tap)
        expect(tap.alias_dir.children.map { it.basename.to_s }).to eq(["foo@2"])
      end
    end

    describe ".commit_prepared_pr" do
      before do
        tap.alias_dir.mkpath
        FileUtils.ln_s tap.path/"Formula/foo.rb", tap.alias_dir/"bar"
        File.write ENV.fetch("GITHUB_EVENT_PATH"), JSON.generate(inputs: { casks: "bar" })
        bumps.write JSON.generate(bar: { base: "deadbeef", version: "1.1", title: "bar 1.1", casks: { bar: "" } })
        allow(tap).to receive(:git_head).and_return("deadbeef")
      end

      it "accepts a requested cask named like a formula alias in the tap" do
        expect(GitHub::API).to receive(:open_rest).and_return([{}])
        described_class.commit_prepared_pr(bumps.to_s, "bar", tap, casks: true)
      end
    end

    it "rejects a prepared bump for a formula outside the tap" do
      expect { described_class.commit_prepared_pr("bumps.json", "bar", tap) }
        .to raise_error(SystemExit).and output(/Unexpected formulae in the prepared bump/).to_stderr
    end

    context "when signing a new branch without a signing key" do
      before do
        allow(Utils).to receive(:safe_popen_read).with("git", "branch", "--show-current").and_return("bump-foo-1.1\n")
        allow(Utils).to receive(:safe_popen_read).with("git", "ls-remote", any_args).and_return("")
        allow(Utils).to receive(:popen_read).with("git", "config", "--get", "user.signingkey").and_return("")
      end

      it "doesn't rebase or sign" do
        expect(SystemCommand).not_to receive(:safe_system)
        described_class.sign_pr(tap)
      end

      it "still writes push=true" do
        described_class.sign_pr(tap)
        expect(File.read(ENV.fetch("GITHUB_OUTPUT"))).to eq("push=true\n")
      end
    end
  end
end
