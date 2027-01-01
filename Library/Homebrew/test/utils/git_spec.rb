# typed: true
# frozen_string_literal: true

require "utils/git"

RSpec.describe Utils::Git do
  let(:file) { "README.md" }
  let(:commits) { {} }

  def file_hash_one = commits.fetch(:readme_added)[0..6]
  def file_hash_two = commits.fetch(:readme_updated)[0..6]

  around do |example|
    described_class.clear_available_cache
    example.run
  ensure
    described_class.clear_available_cache
  end

  before do
    git = "#{HOMEBREW_SHIMS_PATH}/shared/git"

    HOMEBREW_CACHE.cd do
      system git, "init"

      File.write("README.md", "README")
      system git, "add", "README.md"
      system git, "commit", "-m", "File added"
      commits[:readme_added] = Utils.popen_read("git", "rev-parse", "HEAD", err: :err)

      File.write("README.md", "# README")
      system git, "add", "README.md"
      system git, "commit", "-m", "written to File"
      commits[:readme_updated] = Utils.popen_read("git", "rev-parse", "HEAD", err: :err)

      File.write("LICENSE.txt", "LICENCE")
      system git, "add", "LICENSE.txt"
      system git, "commit", "-m", "File added"
      commits[:licence_added] = Utils.popen_read("git", "rev-parse", "HEAD", err: :err)

      File.write("LICENSE.txt", "LICENSE")
      system git, "add", "LICENSE.txt"
      system git, "commit", "-m", "written to File"

      File.write("LICENSE.txt", "test")
      system git, "add", "LICENSE.txt"
      system git, "commit", "-m", "written to File"
      commits[:cherry_pick] = Utils.popen_read("git", "rev-parse", "HEAD", err: :err)
      system git, "reset", "--hard", "HEAD^"
    end
  end

  describe "#cherry_pick!" do
    it "can cherry pick a commit" do
      expect(described_class.cherry_pick!(HOMEBREW_CACHE, commits[:cherry_pick][0..6])).to be_truthy
    end

    it "aborts when cherry picking an existing hash" do
      ENV["GIT_MERGE_VERBOSITY"] = "5" # Consistent output across git versions
      expect do
        described_class.cherry_pick!(HOMEBREW_CACHE, file_hash_one)
      end.to raise_error(ErrorDuringExecution, /Merge conflict in README.md/)
    end
  end

  describe "#last_revision_commit_of_file" do
    it "gives last revision commit when before_commit is nil" do
      expect(
        described_class.last_revision_commit_of_file(HOMEBREW_CACHE, file),
      ).to eq(file_hash_one)
    end

    it "gives revision commit based on before_commit when it is not nil" do
      expect(
        described_class.last_revision_commit_of_file(HOMEBREW_CACHE,
                                                     file,
                                                     before_commit: file_hash_two),
      ).to eq(file_hash_two)
    end
  end

  describe "#file_at_commit" do
    it "returns file contents when file exists" do
      expect(described_class.file_at_commit(HOMEBREW_CACHE, file, file_hash_one)).to eq("README")
    end

    it "returns empty when file doesn't exist" do
      expect([
        described_class.file_at_commit(HOMEBREW_CACHE, "foo.txt", file_hash_one),
        described_class.file_at_commit(HOMEBREW_CACHE, "LICENSE.txt", file_hash_one),
      ]).to all(eq(""))
    end
  end

  describe "::changed_files" do
    it "diffs against the `origin/HEAD` merge-base, ignoring a stale local default branch" do
      git = "#{HOMEBREW_SHIMS_PATH}/shared/git"
      HOMEBREW_CACHE.cd do
        system git, "checkout", "--quiet", "-b", "feature"
        system git, "update-ref", "refs/remotes/origin/HEAD", "HEAD" # up-to-date upstream
        system git, "branch", "--force", "main", "HEAD~2" # stale local default branch
        File.write("README.md", "changed")
      end

      expect(described_class.changed_files(HOMEBREW_CACHE)).to eq(["README.md"])
    end
  end

  describe "::get_tar_commit_id" do
    subject { described_class.get_tar_commit_id(archive) }

    let(:archive) { mktmpdir/"test.tar" }
    let(:commit) { HOMEBREW_CACHE.cd { Utils.popen_read("git", "rev-parse", "HEAD", err: :err).chomp } }

    test_each(%w[test.tar test.tar.gz]) do |filename|
      it "reads the commit from a git archive named #{filename}" do
        archive = mktmpdir/filename
        system "#{HOMEBREW_SHIMS_PATH}/shared/git", "-C", HOMEBREW_CACHE.to_s, "archive", "-o", archive.to_s, commit

        expect(described_class.get_tar_commit_id(archive)).to eq(commit)
      end
    end

    context "when input is a manual tarball" do
      before do
        system "tar", "--create", "--file", archive, "--directory", HOMEBREW_CACHE.to_s, "."
      end

      it { is_expected.to be_nil }
    end

    context "when input doesn't exist" do
      it { is_expected.to be_nil }
    end
  end

  describe "#last_revision_commit_of_files" do
    let(:files) { ["README.md", "LICENSE.txt"] }

    context "when before_commit is nil" do
      it "gives last revision commit" do
        expect(
          described_class.last_revision_commit_of_files(HOMEBREW_CACHE, files),
        ).to eq([commits[:licence_added][0..6], ["LICENSE.txt"]])
      end
    end

    context "when before_commit is not nil" do
      it "gives last revision commit" do
        expect(
          described_class.last_revision_commit_of_files(HOMEBREW_CACHE,
                                                        files,
                                                        before_commit: file_hash_two),
        ).to eq([commits[:readme_updated][0..6], ["README.md"]])
      end
    end
  end

  describe "#last_revision_of_file" do
    it "returns last revision of file" do
      expect(
        described_class.last_revision_of_file(HOMEBREW_CACHE,
                                              HOMEBREW_CACHE/file),
      ).to eq("README")
    end

    it "returns last revision of file based on before_commit" do
      expect(
        described_class.last_revision_of_file(HOMEBREW_CACHE, HOMEBREW_CACHE/file,
                                              before_commit: "0..3"),
      ).to eq("# README")
    end
  end

  describe "::available?" do
    it "returns true if git --version command succeeds" do
      expect(described_class).to be_available
    end

    it "returns false if git --version command does not succeed" do
      stub_const("HOMEBREW_SHIMS_PATH", HOMEBREW_PREFIX/"bin/shim")
      expect(described_class).not_to be_available
    end
  end

  describe "::path" do
    it "returns nil when git is not available" do
      stub_const("HOMEBREW_SHIMS_PATH", HOMEBREW_PREFIX/"bin/shim")
      expect(described_class.path).to be_nil
    end

    it "returns path of git when git is available" do
      expect(described_class.path).to end_with("git")
    end
  end

  describe "::version" do
    test_each([true, false]) do |success|
      it "invalidates selection after an invalid version probe (success: #{success})" do
        selection_cache = write_test_file(HOMEBREW_CACHE/"tool-selection/git", "cached selection")
        status = instance_double(Process::Status, success?: success)
        stdout = success ? "invalid version" : "git version 99.0.0"
        allow(described_class).to receive(:system_command)
          .and_return(instance_double(SystemCommand::Result, to_a: [stdout, "", status]))

        expect([described_class.version, selection_cache.exist?]).to eq([Version::NULL, false])
      end
    end

    it "returns null when git is not available" do
      stub_const("HOMEBREW_SHIMS_PATH", HOMEBREW_PREFIX/"bin/shim")
      expect(described_class.version).to be Version::NULL
    end

    it "returns version of git when git is available" do
      expect(described_class.version).to be > Version::NULL
    end
  end

  describe "::ensure_installed!" do
    it "doesn't fail if git already available" do
      expect { described_class.ensure_installed! }.not_to raise_error
    end

    context "when git is not already available" do
      before do
        stub_const("HOMEBREW_SHIMS_PATH", HOMEBREW_PREFIX/"bin/shim")
      end

      it "can't install brewed git if homebrew/core and the API are unavailable" do
        ENV["HOMEBREW_NO_INSTALL_FROM_API"] = "1"
        allow_any_instance_of(Pathname).to receive(:directory?).and_return(false)
        expect { described_class.ensure_installed! }.to raise_error("Git is unavailable")
      end

      it "installs Git through the API without accepting the system stub" do
        ENV.delete("HOMEBREW_TEST_GENERIC_OS")
        ENV.delete("HOMEBREW_NO_INSTALL_FROM_API")
        allow(CoreTap.instance).to receive(:installed?).and_return(false)
        allow(described_class).to receive(:available?).and_return(false)
        formula = instance_double(Formula)
        allow(Formula).to receive(:[]).with("git").and_return(formula)
        allow(formula).to receive(:ensure_installed!).with(no_args) do
          allow(described_class).to receive(:available?).and_return(true)
        end

        expect { described_class.ensure_installed! }.not_to raise_error
      end

      it "raises error if can't install git" do
        allow(CoreTap.instance).to receive(:installed?).and_return(true)
        formula_double = instance_double(Formula)
        allow(Formula).to receive(:[]).with("git").and_return(formula_double)
        allow(formula_double).to receive(:ensure_installed!).with(no_args).and_raise(RuntimeError)

        expect { described_class.ensure_installed! }.to raise_error("Git is unavailable")
      end

      it "keeps using the git shim after the formula install helper", :aggregate_failures do
        ENV.delete("HOMEBREW_TEST_GENERIC_OS")
        expect(described_class).to receive(:available?).and_return(false)
        allow(CoreTap.instance).to receive(:installed?).and_return(true)
        formula_double = instance_double(Formula)
        allow(Formula).to receive(:[]).with("git").and_return(formula_double)
        allow(formula_double).to receive(:ensure_installed!).with(no_args).and_return(formula_double)
        expect(described_class).to receive(:available?).and_return(true)

        described_class.ensure_installed!

        expect(described_class.git).to eq(HOMEBREW_SHIMS_PATH/"shared/git")
      end
    end
  end

  describe "::set_name_email!" do
    def git_identity
      %w[GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL].map { |name| ENV.fetch(name) }
    end

    before do
      ENV["HOMEBREW_GIT_NAME"] = "Brew"
      ENV["HOMEBREW_GIT_EMAIL"] = "brew@example.com"
    end

    it "sets the author and committer to Homebrew's Git identity" do
      described_class.set_name_email!

      expect(git_identity).to eq(["Brew", "brew@example.com", "Brew", "brew@example.com"])
    end

    it "prefers Homebrew's Git committer identity for the committer" do
      ENV["HOMEBREW_GIT_COMMITTER_NAME"] = "Committer"
      ENV["HOMEBREW_GIT_COMMITTER_EMAIL"] = "committer@example.com"

      described_class.set_name_email!

      expect(git_identity).to eq(["Brew", "brew@example.com", "Committer", "committer@example.com"])
    end
  end

  describe "::setup_gpg!" do
    it "prepends Homebrew's GnuPG to the PATH when it is installed" do
      gnupg_bin = HOMEBREW_PREFIX/"opt/gnupg/bin"
      gnupg_bin.mkpath

      described_class.setup_gpg!

      expect(ENV.fetch("PATH")).to start_with("#{gnupg_bin}:")
    end
  end

  describe "::remote_exists?" do
    it "returns true when git is not available" do
      stub_const("HOMEBREW_SHIMS_PATH", HOMEBREW_PREFIX/"bin/shim")
      expect(described_class).to be_remote_exists("blah")
    end

    context "when git is available" do
      it "terminates options before the URL" do
        expect(SystemCommand).to receive(:quiet_system)
          .with("git", "ls-remote", "--end-of-options", "-u:evil")
          .and_return(false)

        described_class.remote_exists?("-u:evil")
      end

      it "returns true when git remote exists", :needs_network do
        git = "#{HOMEBREW_SHIMS_PATH}/shared/git"
        url = "https://github.com/Homebrew/homebrew.github.io"
        repo = HOMEBREW_CACHE/"hey"
        repo.mkpath

        repo.cd do
          system git, "init"
          system git, "remote", "add", "origin", url
        end

        expect(described_class).to be_remote_exists(url)
      end

      it "returns false when git remote does not exist" do
        expect(described_class).not_to be_remote_exists("blah")
      end
    end
  end
end
