# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/bump-unversioned-casks"

RSpec.describe Homebrew::DevCmd::BumpUnversionedCasks do
  it_behaves_like "parseable arguments"

  it "skips an unsuitable Cask", :cask, :integration_test do
    caskfile = CoreCaskTap.instance.cask_dir/"versioned-test.rb"
    caskfile.write <<~RUBY
      cask "versioned-test" do
        version "1.0"
        sha256 :no_check
        url "https://brew.sh/versioned-test-1.0.zip"
      end
    RUBY
    CoreCaskTap.instance.clear_cache

    expect { brew "bump-unversioned-casks", "--dry-run", caskfile }
      .to output(/Unversioned Casks: 1.*Checking versioned-test/m).to_stdout
      .and output(/Skipping, not a single-app or PKG cask/).to_stderr
      .and be_a_success
  end

  context "with a cached download that has not changed" do
    sig { returns(Pathname) }
    let(:cached_state_file) { mktmpdir/"state.json" }

    before do
      write_test_file(CoreCaskTap.instance.new_cask_path("unversioned-test"), <<~RUBY)
        cask "unversioned-test" do
          version "1.0"
          sha256 :no_check

          url "https://brew.sh/unversioned-test.zip"
        end
      RUBY
      CoreCaskTap.instance.clear_cache
      allow(Utils::GemSetup).to receive(:install_bundler_gems!)
      allow(Homebrew::UnversionedCaskChecker).to receive(:new)
        .and_return(instance_double(Homebrew::UnversionedCaskChecker, single_app_cask?: true))
      allow(Cask::Download).to receive(:new)
        .and_return(instance_double(Cask::Download, time_file_size: [Time.utc(2026, 1, 2), 1024]))
      cached_state_file.write JSON.generate({
        "unversioned-test" => { "sha256" => "cached", "time" => "2026-01-02T00:00:00Z", "file_size" => 1024 },
      })
    end

    it "keeps the cached checksum", :aggregate_failures do
      expect { described_class.new(["--state-file=#{cached_state_file}", "unversioned-test"]).run }
        .to output(/Checking unversioned-test/).to_stdout
      expect(JSON.parse(cached_state_file.read).dig("unversioned-test", "sha256")).to eq("cached")
    end
  end

  describe "#run" do
    sig { returns(Pathname) }
    def state_file = HOMEBREW_CACHE/"bump_unversioned_casks.json"

    sig { returns(Pathname) }
    def download = write_test_file(HOMEBREW_CACHE/"unversioned-test.zip", "new release")

    sig { params(token: String).returns(Pathname) }
    def cask_path(token = "unversioned-test") = CoreCaskTap.instance.new_cask_path(token)

    sig { params(flags: String, tokens: T::Array[String]).returns(Homebrew::DevCmd::BumpUnversionedCasks) }
    def command(*flags, tokens: ["unversioned-test"])
      tokens.each do |token|
        write_test_file(cask_path(token), <<~RUBY)
          cask "#{token}" do
            version "1.0"
            sha256 :no_check

            url "https://brew.sh/#{token}.zip"
          end
        RUBY
      end
      CoreCaskTap.instance.clear_cache
      described_class.new([*flags, *tokens])
    end

    sig { params(version: T.nilable(String)).void }
    def stub_downloaded_version(version)
      installer = instance_double(Cask::Installer, download:)
      allow(Homebrew::UnversionedCaskChecker).to receive(:new).and_return(
        instance_double(Homebrew::UnversionedCaskChecker, single_app_cask?: true, installer:,
                                                          guess_cask_version: version),
      )
    end

    before do
      allow(Utils::GemSetup).to receive(:install_bundler_gems!)
      allow(Cask::Download).to receive(:new)
        .and_return(instance_double(Cask::Download, time_file_size: [Time.utc(2026, 1, 2), 1024]))
    end

    it "bumps a cask whose download contains a new version and caches what it checked", :aggregate_failures do
      stub_downloaded_version("2.0")
      custom_state_file = HOMEBREW_CACHE/"state/custom.json"
      bump = command("--state-file=#{custom_state_file}")
      expect(bump).to receive(:system_command!).with(HOMEBREW_BREW_FILE, args: [
        "bump-cask-pr", "--version", "2.0", "--sha256", ":no_check",
        "--message", "Automatic update via `brew bump-unversioned-casks`.", cask_path
      ])

      expect { bump.run }.to output(/Bumping unversioned-test from 1\.0 to 2\.0/).to_stdout
      expect(JSON.parse(custom_state_file.read)).to match(
        "unversioned-test" => {
          "sha256"     => download.sha256,
          "check_time" => a_string_matching(/\A\d{4}-\d{2}-\d{2}T/),
          "time"       => "2026-01-02T00:00:00Z",
          "file_size"  => 1024,
        },
      )
    end

    it "previews the bump without caching state when doing a dry run", :aggregate_failures do
      stub_downloaded_version("2.0")
      bump = command("--dry-run")
      expect(bump).to receive(:system_command!).with(HOMEBREW_BREW_FILE, args: array_including("--dry-run"))

      expect { bump.run }.to output(/Would bump unversioned-test from 1\.0 to 2\.0/).to_stdout
      expect(state_file).not_to exist
    end

    it "reports a failed bump and still caches what it checked", :aggregate_failures do
      stub_downloaded_version("2.0")
      bump = command
      allow(bump).to receive(:system_command!)
        .and_raise(ErrorDuringExecution.new(["brew", "bump-cask-pr"], status: 1))

      expect { bump.run }
        .to output(/Failure while executing; `brew bump-cask-pr` exited with 1/).to_stderr.and output.to_stdout
      expect(JSON.parse(state_file.read).fetch("unversioned-test")).to include("sha256" => download.sha256)
    end

    it "does not bump a cask whose download contains the current version", :aggregate_failures do
      stub_downloaded_version("1.0")
      bump = command
      expect(bump).not_to receive(:system_command!)

      expect { bump.run }.to output(/Cask unversioned-test is up-to-date at 1\.0/).to_stdout
    end

    it "does not guess the version of a download whose checksum is already cached", :aggregate_failures do
      checker = instance_double(Homebrew::UnversionedCaskChecker,
                                single_app_cask?: true,
                                installer:        instance_double(Cask::Installer, download:))
      allow(Homebrew::UnversionedCaskChecker).to receive(:new).and_return(checker)
      state_file.write JSON.generate({ "unversioned-test" => { "sha256" => download.sha256 } })
      expect(checker).not_to receive(:guess_cask_version)

      expect { command.run }.to output(/Checking unversioned-test/).to_stdout
    end

    it "does not download a cask whose remote time and size are unchanged", :aggregate_failures do
      installer = instance_double(Cask::Installer)
      allow(Homebrew::UnversionedCaskChecker).to receive(:new)
        .and_return(instance_double(Homebrew::UnversionedCaskChecker, single_app_cask?: true, installer:))
      state_file.write JSON.generate({
        "unversioned-test" => { "time" => "2026-01-02T00:00:00Z", "file_size" => 1024 },
      })
      expect(installer).not_to receive(:download)

      expect { command.run }.to output(/Checking unversioned-test/).to_stdout
    end

    it "treats a download whose remote time and size cannot be resolved as unchanged", :aggregate_failures do
      installer = instance_double(Cask::Installer)
      allow(Homebrew::UnversionedCaskChecker).to receive(:new)
        .and_return(instance_double(Homebrew::UnversionedCaskChecker, single_app_cask?: true, installer:))
      download_metadata = instance_double(Cask::Download)
      allow(download_metadata).to receive(:time_file_size).and_raise(ArgumentError)
      allow(Cask::Download).to receive(:new).and_return(download_metadata)
      expect(installer).not_to receive(:download)

      expect { command.run }.to output(/Checking unversioned-test/).to_stdout
      expect(JSON.parse(state_file.read).fetch("unversioned-test")).to include("time" => nil, "file_size" => nil)
    end

    it "reports a download that fails and caches no checksum", :aggregate_failures do
      installer = instance_double(Cask::Installer)
      allow(installer).to receive(:download).and_raise("download failed")
      allow(Homebrew::UnversionedCaskChecker).to receive(:new)
        .and_return(instance_double(Homebrew::UnversionedCaskChecker, single_app_cask?: true, installer:))

      expect { command.run }.to output(/Error: download failed/).to_stderr.and output.to_stdout
      expect(JSON.parse(state_file.read).fetch("unversioned-test")).to include("sha256" => nil)
    end

    it "reports a timeout while guessing the version and still caches the checksum", :aggregate_failures do
      checker = instance_double(Homebrew::UnversionedCaskChecker,
                                single_app_cask?: true,
                                installer:        instance_double(Cask::Installer, download:))
      allow(checker).to receive(:guess_cask_version).and_raise(Timeout::Error)
      allow(Homebrew::UnversionedCaskChecker).to receive(:new).and_return(checker)

      expect { command.run }
        .to output(/Timed out guessing version for cask 'unversioned-test'/).to_stderr.and output.to_stdout
      expect(JSON.parse(state_file.read).fetch("unversioned-test")).to include("sha256" => download.sha256)
    end

    it "skips a cask checked within the last 24 hours", :aggregate_failures do
      stub_downloaded_version("2.0")
      state = JSON.generate({ "unversioned-test" => { "check_time" => Time.now.iso8601 } })
      state_file.write state
      expect(Cask::Download).not_to receive(:new)

      expect { command.run }
        .to output(/Skipping, already checked within the last 24 hours/).to_stderr.and output.to_stdout
      expect(state_file.read).to eq(state)
    end

    it "checks casks without cached state first, then the least recently checked" do
      unsuitable = instance_double(Homebrew::UnversionedCaskChecker, single_app_cask?: false, single_pkg_cask?: false,
                                                                     single_qlplugin_cask?: false)
      allow(Homebrew::UnversionedCaskChecker).to receive(:new).and_return(unsuitable)
      state_file.write JSON.generate({
        "checked-recently" => { "check_time" => "2026-01-02T00:00:00Z" },
        "checked-earlier"  => { "check_time" => "2026-01-01T00:00:00Z" },
      })

      expect { command(tokens: %w[checked-recently checked-earlier unchecked]).run }
        .to output(/Checking unchecked\n.*Checking checked-earlier\n.*Checking checked-recently\n/m).to_stdout
        .and output(/Skipping, not a single-app or PKG cask/).to_stderr
    end
  end
end
