# typed: true
# frozen_string_literal: true

require "system_command"

require "git_repository"

RSpec.describe GitRepository do
  subject(:git_repo) { described_class.new(clone_path) }

  def branch_name = "main"
  let(:tag_name) { branch_name }
  let(:repo_root) { mktmpdir }
  let(:clone_path) { repo_root/"clone" }

  before do
    SystemCommand.safe_system Utils::Git.git, "-c", "init.defaultBranch=#{branch_name}", "init", "--bare",
                              (repo_root/"origin.git")

    (repo_root/"work").mkpath
    (repo_root/"work").cd do
      SystemCommand.safe_system Utils::Git.git, "-c", "init.defaultBranch=#{branch_name}", "init"
      Pathname("README.md").write("README")
      SystemCommand.safe_system Utils::Git.git, "add", "README.md"
      SystemCommand.safe_system Utils::Git.git, "commit", "-m", "init"
      SystemCommand.safe_system Utils::Git.git, "remote", "add", "origin", (repo_root/"origin.git")
      SystemCommand.safe_system Utils::Git.git, "push", "-u", "origin",
                                "refs/heads/#{branch_name}:refs/heads/#{branch_name}"
      SystemCommand.safe_system Utils::Git.git, "tag", tag_name
      SystemCommand.safe_system Utils::Git.git, "push", "origin", "refs/tags/#{tag_name}"
    end

    (repo_root/"origin.git").cd do
      SystemCommand.safe_system Utils::Git.git, "symbolic-ref", "HEAD", "refs/heads/#{branch_name}"
    end

    SystemCommand.safe_system Utils::Git.git, "clone", (repo_root/"origin.git"), clone_path
    clone_path.cd do
      SystemCommand.safe_system Utils::Git.git, "remote", "set-head", "origin", "--auto"
    end
  end

  it "reads the origin URL when the global Git config is unusable" do
    global_config = repo_root/"global.gitconfig"
    global_config.write("[broken\n")

    with_env(GIT_CONFIG_GLOBAL: global_config.to_s) do
      expect(git_repo.origin_url).to eq((repo_root/"origin.git").to_s)
    end
  end

  describe "#shallow?" do
    let(:shallow_path) { repo_root/"shallow" }
    let(:worktree_path) { repo_root/"shallow-worktree" }

    before do
      SystemCommand.safe_system Utils::Git.git, "clone", "--depth", "1", "file://#{repo_root}/origin.git",
                                shallow_path
      SystemCommand.safe_system Utils::Git.git, "-C", shallow_path, "worktree", "add", "--detach", worktree_path
    end

    it "detects a shallow clone through its linked worktree but not a full clone" do
      expect([
        described_class.new(shallow_path).shallow?,
        described_class.new(worktree_path).shallow?,
        git_repo.shallow?,
      ]).to eq [true, true, false]
    end
  end

  describe "#origin_url" do
    it "reads the origin URL from .git/config without spawning Git" do
      allow(git_repo).to receive(:popen_git).and_raise("Git should not be spawned")
      expect(git_repo.origin_url).to eq((repo_root/"origin.git").to_s)
    end

    it "falls back to Git when the config has more than one origin URL" do
      other_url = "https://brew.sh/other.git"
      config = clone_path/".git/config"
      config.write(%Q(#{config.read}[remote "origin"]\n\turl = #{other_url}\n))
      expect(git_repo.origin_url).to eq(other_url)
    end

    it "returns nil when .git/config cannot be read" do
      (clone_path/".git/config").chmod(0000)

      expect(git_repo.origin_url).to be_nil
    end
  end

  describe "#last_commit_date" do
    it "returns the date of the last commit" do
      ENV["GIT_COMMITTER_DATE"] = "2020-01-02T03:04:05+0000"
      SystemCommand.safe_system Utils::Git.git, "-C", clone_path, "commit", "--allow-empty", "-m", "dated"

      expect(git_repo.last_commit_date).to eq("2020-01-02")
    end
  end

  describe "#origin_has_branch?" do
    it "only finds branches that exist on origin", :aggregate_failures do
      expect(git_repo.origin_has_branch?(branch_name)).to be true
      expect(git_repo.origin_has_branch?("missing")).to be false
    end
  end

  describe "#rename_branch" do
    it "renames a local branch" do
      git_repo.rename_branch(old: branch_name, new: "trunk")

      expect(git_repo.branch_name).to eq("trunk")
    end
  end

  describe "#set_upstream_branch" do
    it "makes a local branch track a branch on origin" do
      SystemCommand.safe_system Utils::Git.git, "-C", clone_path, "branch", "--no-track", "feature", "HEAD"

      git_repo.set_upstream_branch(local: "feature", origin: branch_name)

      expect(Utils.popen_read(Utils::Git.git, "-C", clone_path, "rev-parse", "--abbrev-ref", "feature@{upstream}"))
        .to eq("origin/#{branch_name}\n")
    end
  end

  describe "#set_head_origin_auto" do
    it "restores the default origin branch" do
      SystemCommand.safe_system Utils::Git.git, "-C", clone_path, "remote", "set-head", "origin", "--delete"

      expect { git_repo.set_head_origin_auto }
        .to change(git_repo, :origin_branch_name).from(nil).to(branch_name)
    end
  end

  describe "#head_info" do
    it "returns the HEAD commit hash, relative commit time and branch name in one Git invocation",
       :aggregate_failures do
      expect(git_repo.head_info).to eq([git_repo.head_ref, git_repo.last_committed, branch_name])

      clone_path.cd do
        SystemCommand.safe_system Utils::Git.git, "checkout", "--quiet", "--detach"
      end
      expect(git_repo.head_info[2]).to eq("HEAD")

      expect(described_class.new(repo_root/"nonexistent").head_info).to eq([nil, nil, nil])
    end
  end

  describe "when the origin has a branch and tag with the same name" do
    it "disambiguates branch_name, origin_branch_name, and default_origin_branch?", :aggregate_failures do
      expect(git_repo.branch_name).to eq(branch_name)
      expect(git_repo.origin_branch_name).to eq(branch_name)
      expect(git_repo.default_origin_branch?).to be true

      clone_path.cd do
        SystemCommand.safe_system Utils::Git.git, "checkout", "-b", "feature"
      end

      expect(git_repo.default_origin_branch?).to be false
    end

    it "returns HEAD when detached at a tag" do
      clone_path.cd do
        SystemCommand.safe_system Utils::Git.git, "checkout", "refs/tags/#{tag_name}"
      end

      expect(git_repo.branch_name).to eq("HEAD")
    end

    it "disambiguates branch_name when refs/stash exists" do
      clone_path.cd do
        SystemCommand.safe_system Utils::Git.git, "checkout", "-b", "stash"
        Pathname("README.md").write("README stash")
        SystemCommand.safe_system Utils::Git.git, "stash", "--include-untracked"
      end

      expect(git_repo.branch_name).to eq("stash")
    end

    it "preserves branch names starting with heads/" do
      clone_path.cd do
        SystemCommand.safe_system Utils::Git.git, "checkout", "-b", "heads/feature"
      end

      expect(git_repo.branch_name).to eq("heads/feature")
    end

    it "raises on unexpected ref prefixes", :aggregate_failures do
      allow(git_repo).to receive(:popen_git)
        .with("rev-parse", "--symbolic-full-name", "HEAD", safe: false)
        .and_return("refs/tags/#{tag_name}")
      allow(git_repo).to receive(:popen_git)
        .with("symbolic-ref", "-q", "refs/remotes/origin/HEAD")
        .and_return("refs/tags/#{tag_name}")

      expect { git_repo.branch_name }.to raise_error(RuntimeError, /Unexpected HEAD ref/)
      expect { git_repo.origin_branch_name }.to raise_error(RuntimeError, %r{Unexpected origin/HEAD ref})
    end
  end
end
