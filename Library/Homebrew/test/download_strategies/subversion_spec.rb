# typed: true
# frozen_string_literal: true

require "download_strategy"
require "utils/svn"

RSpec.describe SubversionDownloadStrategy do
  subject(:strategy) { described_class.new(url, "foo", version, **specs) }

  let(:url) { "https://example.com/foo.tar.gz" }
  let(:version) { "1.2.3" }
  let(:specs) { {} }

  def command_result(**attributes) = instance_double(SystemCommand::Result, **attributes)

  def svn(*args) = receive(:run).with("svn", hash_including(args:))

  describe "#source_modified_time" do
    it "asks Subversion 1.9 or newer for the last changed date" do
      allow(Utils::Svn).to receive(:version).and_return("1.14.5")
      allow(SystemCommand).to receive(:run)
        .with("svn", hash_including(args:  ["info", "--show-item", "last-changed-date"],
                                    chdir: strategy.cached_location))
        .and_return(command_result(stdout: "2024-01-02T03:04:05.000000Z\n"))

      expect(strategy.source_modified_time).to eq(Time.utc(2024, 1, 2, 3, 4, 5))
    end

    context "with Subversion older than 1.9" do
      before { allow(Utils::Svn).to receive(:version).and_return("1.8.19") }

      it "reads the last changed date from the checkout's information" do
        allow(SystemCommand).to svn("info").and_return(command_result(stdout: <<~EOS))
          Path: .
          Last Changed Date: 2024-01-02 03:04:05 +0000 (Tue, 02 Jan 2024)
        EOS

        expect(strategy.source_modified_time).to eq(Time.utc(2024, 1, 2, 3, 4, 5))
      end

      it "raises an error when the checkout's information has no last changed date" do
        allow(SystemCommand).to svn("info").and_return(command_result(stdout: ""))

        expect { strategy.source_modified_time }.to raise_error(
          RuntimeError,
          "Cannot determine the last changed date of the Subversion checkout in #{strategy.cached_location}",
        )
      end
    end
  end

  describe "#last_commit" do
    it "returns the revision of the checkout" do
      allow(SystemCommand).to receive(:run)
        .with("svn", hash_including(args: ["info", "--show-item", "revision"], chdir: strategy.cached_location))
        .and_return(command_result(stdout: "42\n"))

      expect(strategy.last_commit).to eq("42")
    end
  end

  describe "#fetch with a cached checkout" do
    before do
      strategy.quiet!
      (strategy.cached_location/".svn").mkpath
    end

    it "updates a checkout of the same URL in place" do
      allow(SystemCommand).to svn("info").and_return(command_result(stdout: "Path: .\nURL: #{url}\n"))
      allow(SystemCommand).to svn("switch", url, strategy.cached_location).and_return(command_result(success?: true))

      expect(SystemCommand).to receive(:run)
        .with("svn", hash_including(args: ["update", "--quiet"], chdir: strategy.cached_location.to_s))
        .and_return(command_result)

      strategy.fetch
    end

    it "replaces a checkout of another URL", :aggregate_failures do
      allow(SystemCommand).to svn("info").and_return(command_result(stdout: "Path: .\nURL: #{url}/old\n"))

      expect(SystemCommand).to svn("checkout", "--quiet", "--", url, strategy.cached_location) do
        expect(strategy.cached_location).not_to exist
        command_result
      end

      strategy.fetch
    end
  end

  describe "#fetch" do
    before do
      allow(strategy).to receive(:repo_url).and_return("#{url}/old")
    end

    it "preserves the selected tool and original download error", :aggregate_failures do
      selection_cache = write_test_file(HOMEBREW_CACHE/"tool-selection/svn", "cached selection")
      error = ErrorDuringExecution.new(["svn", "checkout"], status: 1)
      allow(strategy).to receive(:system_command!).and_raise(error)

      expect { strategy.fetch }.to raise_error(error) { expect(selection_cache).to exist }
    end

    context "with :trust_cert set" do
      let(:specs) { { trust_cert: true } }

      before do
        allow(Utils::Svn).to receive(:version).and_return("1.14.5")
      end

      it "adds the appropriate svn args" do
        expect(strategy).to receive(:system_command!)
          .with("svn", hash_including(args: array_including("--trust-server-cert", "--non-interactive")))
          .and_return(instance_double(SystemCommand::Result))

        strategy.fetch
      end
    end

    context "with :revision set" do
      let(:specs) { { revision: "10" } }

      it "adds svn arguments for :revision" do
        expect(strategy).to receive(:system_command!)
          .with("svn", hash_including(args: array_including_cons("-r", "10")))
          .and_return(instance_double(SystemCommand::Result))

        strategy.fetch
      end
    end

    context "with :revisions set" do
      let(:specs) { { revisions: { trunk: "10", "external" => "11" } } }

      let(:command_call) do
        receive(:system_command!)
          .with("svn", hash_including(args: ["checkout", "--quiet", "-r", "11", "--ignore-externals", "--",
                                             external_url, strategy.cached_location/"external"]))
          .and_return(instance_double(SystemCommand::Result))
      end

      let(:external_url) { "-example" }

      before do
        allow(strategy).to receive(:silent_command)
          .with("svn", args: ["propget", "svn:externals", strategy.cached_location])
          .and_return(instance_double(SystemCommand::Result, stdout: "external #{external_url}\n"))
      end

      it "keeps checkout operands after options", :aggregate_failures do
        expect(strategy).to receive(:system_command!)
          .with("svn", hash_including(args: ["checkout", "--quiet", "-r", "10", "--ignore-externals", "--", url,
                                             strategy.cached_location]))
          .and_return(instance_double(SystemCommand::Result))
        expect(strategy).to command_call

        strategy.fetch
      end
    end
  end
end
