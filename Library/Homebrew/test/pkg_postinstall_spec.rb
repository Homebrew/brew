# typed: strict
# frozen_string_literal: true

require "open3"
require "socket"

RSpec.describe "package postinstall", type: :system do
  sig { returns(Pathname) }
  let(:test_root) { mktmpdir }

  sig { returns(T::Hash[String, T.nilable(String)]) }
  let(:git_env) do
    # Git 2.30 still looks for global configuration under HOME and XDG_CONFIG_HOME.
    config_env = Utils::Git.no_global_config_env.merge("GIT_CONFIG_NOSYSTEM" => "1",
                                                       "HOME" => mktmpdir.to_s, "XDG_CONFIG_HOME" => "")
    Utils.safe_popen_read(config_env, Utils::Git.git, "rev-parse", "--local-env-vars")
         .split
         .to_h { |name| [name, nil] }
         .merge(config_env)
  end

  sig { returns(Integer) }
  let(:git_exit_status) { 0 }

  sig { returns(Pathname) }
  def prefix = test_root/"prefix"

  sig { returns(Pathname) }
  def payload = test_root/"db/payload"

  sig { returns(Pathname) }
  def commands = test_root/"commands"

  sig {
    params(script: String, install_uid: Integer, prefix_uid: Integer, parent_mode: String,
           install_groups: String, primary_group: String, initial_umask: String, child_umask: String,
           developer_tools: T::Boolean, sudo_available: T::Boolean, caller_uid: Integer,
           developer_dir: String).returns([String, String, Process::Status])
  }
  def result(script = "postinstall", install_uid: Process.uid, prefix_uid: install_uid, parent_mode: "drwxr-xr-x",
             install_groups: "staff admin", primary_group: "staff", initial_umask: "000", child_umask: "000",
             developer_tools: true, sudo_available: true, caller_uid: 0,
             developer_dir: "#{test_root}/Developer Tools")
    Open3.capture3("/bin/bash", "-c", <<~SH)
      umask #{initial_umask}
      id() {
        if [[ "$#" == 1 && "$1" == -u ]]; then echo #{caller_uid}; return; fi
        case "$1" in
          -Gn) echo "#{install_groups}" ;;
          -gn) echo "#{primary_group}" ;;
          *) echo #{install_uid} ;;
        esac
      }
      stat() {
        case "$2" in
          '%HT %u %Lp %l') echo 'Regular File 0 600 1' ;;
          '%u %Sp') if [[ "$3" == "#{prefix.parent}" ]]; then echo '0 #{parent_mode}'; else echo '0 drwxr-xr-x'; fi ;;
          '%u') echo #{prefix_uid} ;;
          *) return 1 ;;
        esac
      }
      ls() { echo 'drwxr-xr-x 1 root wheel'; }
      pkgutil() {
        case "$1" in --pkgs) echo sh.brew.homebrew ;; --files) echo .git/HEAD ;; *) return 1 ;; esac
      }
      chown() { echo "chown $*" >> "#{commands}"; }
      xcode-select() {
        [[ "#{developer_tools}" == true ]] || return 1
        echo "#{developer_dir}"
      }
      command() {
        if [[ "$*" == "-v sudo" && "#{sudo_available}" == false ]]; then return 1; fi
        builtin command "$@"
      }
      sudo() {
        [[ "#{sudo_available}" == true ]] || return 127
        echo "sudo $*" >> "#{commands}"
        [[ "$1" == -u && "$2" == "##{install_uid}" && "$3" == -- ]] || return 1
        shift 3
        (umask #{child_umask}; "$@")
      }
      login() {
        echo "login $1 $2 $3 $4" >> "#{commands}"
        [[ "$1 $2 $3 $4" == "-f -l -q pkg-user" ]] || return 1
        shift 4
        (umask #{child_umask}; "$@") || true
        return 0
      }
      source "#{test_root}/#{script}" "" / /
    SH
  end

  sig { params(args: T.any(String, Pathname)).returns(String) }
  def git(*args)
    SystemCommand.run!(Utils::Git.git, args:, env: git_env).stdout.chomp
  end

  sig { void }
  def stage_payload
    (payload/".git").mkpath
    (payload/".git/HEAD").write "ref: refs/heads/stable\n"
    (payload/"cache_api").mkpath
    (payload/"cache_api/formula.json").write "{}"
  end

  before do
    (prefix/"bin").mkpath
    stage_payload
    (test_root/"Developer Tools/usr/bin").mkpath
    (test_root/"Developer Tools/usr/bin/git").write <<~SH
      #!/bin/bash
      if [[ "$*" == *" fetch "* ]]; then echo "fetch ${GIT_ALLOW_PROTOCOL} ${PKG_TEST_INHERITED-unset}" >> "#{commands}"; fi
      if [[ "$*" == *" tag "* ]]; then echo 7.0.3; fi
      if [[ "$*" == *" rev-parse "* ]]; then echo deadbeef; fi
      if [[ "$*" == *" --get core.excludesFile" ]]; then printf 'command\\0%s\\0' "$HOME/.config/git/ignore"; fi
      if [[ "$*" == *" symbolic-ref --quiet refs/heads/stable" ]]; then exit 1; fi
      exit #{git_exit_status}
    SH
    (test_root/"Developer Tools/usr/bin/git").chmod(0755)
    commands.write ""
    (test_root/"paths").binwrite(["040000 Library", "040000 Library/Homebrew", "100755 bin/brew", ""].join("\0"))
    scripts = HOMEBREW_LIBRARY_PATH.parent.parent/"package/scripts"
    [scripts/"preinstall", scripts/"postinstall", HOMEBREW_LIBRARY_PATH/"utils/macos_user.sh"].each do |file|
      script = file.read
                   .gsub("/opt/homebrew", prefix.to_s)
                   .gsub("/private/var/db/sh.brew.homebrew", payload.to_s)
      # The scripts use the host's tools even when `--generic` makes OS.linux? false.
      if OS.kernel_name == "Linux"
        script = script.gsub("mv -h ", "mv ")
                       .gsub("rm -rfx", "rm -rf --one-file-system")
                       .gsub("cp -cR", "cp --reflink=auto -R")
      end
      (test_root/file.basename).write(script)
    end
    (test_root/"macos_user.sh").append_lines <<~SH
      homebrew-console-user() { echo pkg-user; }
      plutil() { cat "#{test_root}/$2"; }
      homebrew-user-home() { echo "#{test_root}"; }
    SH
    (test_root/"install-launcher").write <<~SH
      #!/bin/bash
      echo "$1" >> "#{test_root}/launcher-owners"
    SH
    (test_root/"install-launcher").chmod(0755)
  end

  it "can run the launcher installer directly and refuses a root owner" do
    script = HOMEBREW_LIBRARY_PATH.parent.parent/"package/scripts/install-launcher"
    _, stderr, status = Open3.capture3(script.to_s, "root")
    expect([status.success?, stderr]).to match([false, /Run as root on macOS|The owner must not be root/])
  end

  it "embeds the package's sudoers script in the standalone shell installer" do
    package = HOMEBREW_LIBRARY_PATH.parent.parent/"package"
    installer = test_root/"install.sh"
    installer.write("before <<'SETUP_SUDO'\nold\nSETUP_SUDO\nafter\n")
    2.times { Utils.safe_popen_read(package/"update-sudoers", installer) }
    policy = (package/"scripts/setup-sudo").read
    expect(installer.read).to eq("before <<'SETUP_SUDO'\n#{policy}SETUP_SUDO\nafter\n")
  end

  context "with optional package sudoers settings" do
    before do
      (test_root/"setup-sudo").write <<~SH
        #!/bin/bash
        echo "$*" >> "#{test_root}/grants"
      SH
      (test_root/"setup-sudo").chmod(0755)
      (test_root/"HOMEBREW_PKG_USER").write("pkg-user")
    end

    it "leaves sudoers alone by default" do
      _, stderr, status = result(install_groups: "staff")
      expect([status.success?, stderr, (test_root/"grants").exist?]).to eq([true, "", false])
    end

    it "uses only the packaged script and requires a separate opt-in for reverse sudo" do
      (prefix/"setup-sudo").write("#!/bin/bash\nexit 1\n")
      (prefix/"setup-sudo").chmod(0755)
      (test_root/"HOMEBREW_PKG_SETUP_SUDO").write("true")
      2.times do
        stage_payload
        _, stderr, status = result(install_groups: "staff")
        raise stderr unless status.success?

        (test_root/"HOMEBREW_PKG_SETUP_REVERSE_SUDO").write("true")
      end
      expect((test_root/"grants").read.lines(chomp: true)).to eq(["pkg-user", "pkg-user --setup-reverse-sudo"])
    end

    it "rejects reverse sudo without a switching grant" do
      (test_root/"HOMEBREW_PKG_SETUP_REVERSE_SUDO").write("true")
      %w[preinstall postinstall].each do |script|
        _, stderr, status = result(script, install_groups: "staff")
        expect([status.success?, stderr]).to match([false, /requires HOMEBREW_PKG_SETUP_SUDO/])
      end
    end

    it "never grants access to a fallback console user" do
      (test_root/"HOMEBREW_PKG_USER").unlink
      (test_root/"HOMEBREW_PKG_SETUP_SUDO").write("true")
      %w[preinstall postinstall].each do |script|
        _, stderr, status = result(script, install_groups: "staff")
        expect([status.success?, stderr]).to match([false, /requires HOMEBREW_PKG_USER/])
      end
    end
  end

  it "provisions the management launcher from the package scripts on install and reinstall" do
    (prefix/"install-launcher").write "#!/bin/bash\nexit 1\n"
    (prefix/"install-launcher").chmod(0755)
    2.times do
      stage_payload
      _, stderr, status = result(developer_tools: false)
      raise stderr unless status.success?
    end
    expect((test_root/"launcher-owners").read.lines(chomp: true)).to eq([Process.uid.to_s] * 2)
  end

  context "when upgrading a package that owned .git" do
    sig { returns(Pathname) }
    def origin = test_root/"origin"

    sig { returns(String) }
    def git_command
      (Utils::Git.path || raise("Git is required")).shellescape
    end

    sig { params(args: T.any(String, Pathname)).returns(String) }
    def previous_git(*args)
      git "--git-dir", prefix/".homebrew-pkg-previous.git", "--work-tree", prefix, *args
    end

    before do
      (test_root/"Developer Tools/usr/bin/git").write <<~SH
        #!/bin/bash
        exec #{git_command} "$@"
      SH
      git "init", "-q", "-b", "stable", origin
      (origin/".gitignore").write "/*\n!/Library\n"
      git "-C", origin, "add", "-f", ".gitignore"
      git "-C", origin, "commit", "-qm", "first"
      git "-C", origin, "tag", "1.0.0"
      git "-C", origin, "branch", "retired", git("-C", origin, "commit-tree", "HEAD^{tree}", "-m", "retired")
      git "clone", "-q", "--no-local", origin, test_root/"first"
      FileUtils.mv(test_root/"first/.git", prefix/".git")
      git "-C", prefix, "branch", "local-work", "origin/retired"
      git "-C", prefix, "commit-graph", "write", "--reachable"
      receipt_packs = (prefix/".git/objects/pack").children

      git "-C", origin, "branch", "-D", "retired"
      git "-C", origin, "commit", "-qm", "packaged", "--allow-empty"
      git "-C", origin, "tag", "1.0.1"
      _, stderr, status = result("preinstall")
      raise stderr unless status.success?

      FileUtils.rm_f receipt_packs
      git "clone", "-q", "--no-local", origin, payload
      stage_payload
      # Allow the local origin and the loopback HTTP server used by the fetch tests.
      script = test_root/"postinstall"
      script.write(script.read.sub("GIT_ALLOW_PROTOCOL=https", "GIT_ALLOW_PROTOCOL=file:http"))
    end

    context "with local history" do
      before do
        previous_git "tag", "999.0.0", "local-work"
        previous_git "remote", "set-url", "origin", test_root/"other-origin"
        (prefix/".homebrew-pkg-previous.git/info/attributes").write "bin/brew filter=upper=case\n"
        previous_git "config", "filter.upper=case.smudge", "tr a-z A-Z"
        (origin/"bin").mkpath
        (origin/"bin/brew").write "latest\n"
        git "-C", origin, "add", "-f", "bin/brew"
        git "-C", origin, "commit", "-qm", "latest"
        git "-C", origin, "tag", "-m", "latest release", "1.0.2"
        git "-C", origin, "tag", "26-tahoe", "1.0.0"
      end

      it "preserves local history and fetches the latest release" do
        _, stderr, status = result
        expect([status.exitstatus, git("-C", prefix, "describe", "--tags", "--exact-match"),
                git("-C", prefix, "show", "-s", "--format=%s", "local-work"),
                (prefix/"bin/brew").read, git("-C", prefix, "status", "--porcelain", "--untracked-files=no"),
                git("-C", prefix, "fsck", "--no-dangling")])
          .to eq([0, "1.0.2", "retired", "latest\n", "", ""]), stderr
      end
    end

    it "can update from the package offline" do
      git "-C", payload, "tag", "1.0.2", git("-C", payload, "commit-tree", "HEAD^{tree}", "-p", "HEAD", "-m", "later")
      FileUtils.mv(origin, test_root/"offline")

      _, stderr, status = result
      expect([status.exitstatus, git("-C", prefix, "describe", "--tags", "--exact-match"),
              git("-C", prefix, "show", "-s", "--format=%s", "local-work")])
        .to eq([0, "1.0.1", "retired"]), stderr
    end

    it "discards partially fetched tags when installing the packaged release" do
      git "-C", origin, "tag", "-f", "1.0.0", "HEAD"
      git "-C", origin, "tag", "1.0.2"
      (prefix/".homebrew-pkg-previous.git/index.lock").write ""

      _, stderr, status = result
      expect([status.exitstatus, git("-C", prefix, "tag", "--points-at", "HEAD")]).to eq([0, "1.0.1"]), stderr
    end

    context "when cleaning the upgraded worktree" do
      before do
        (prefix/".homebrew-pkg-previous.git/info/exclude").append_lines "settings.local"
        (prefix/"Library").mkpath
        (prefix/"Library/settings.local").write "keep"
        (prefix/"Library/scratch.local").write "clean"
      end

      it "honours the live repository's excludes" do
        _, stderr, status = result
        expect([status.exitstatus, prefix.glob("Library/*.local")])
          .to eq([0, [prefix/"Library/settings.local"]]), stderr
      end
    end

    context "with a previous Git checkout containing local files" do
      sig { returns(Pathname) }
      def cmd = prefix/"Library/Homebrew/cmd"

      before do
        write_test_file(cmd/"obsolete.rb", "old command")
        (cmd/"notes.local").write "keep"
        (cmd/"personal.local").write "keep"
        previous_git "add", "-f", cmd/"obsolete.rb"
        previous_git "commit", "-qm", "old command"

        (prefix/".homebrew-pkg-previous.git/info/exclude").append_lines "notes.local"
        (test_root/"gitignore").write "personal.local\n"
        previous_git "config", "core.excludesFile", "~/gitignore"
        (prefix/".homebrew-pkg-previous.git/index.lock").write ""
        # Expose backup directories to git clean, including a previous incomplete backup.
        (origin/".gitignore").append_lines "!/.homebrew-pkg-backup.*/"
        git "-C", origin, "commit", "-qam", "updated ignores"
        git "-C", origin, "tag", "1.0.2"
        saved
      end

      sig { returns(Pathname) }
      let(:saved) { write_test_file(prefix/".homebrew-pkg-backup.older/saved", "keep") }

      it "removes obsolete commands and keeps local exclusions and backups when replacing Git", :aggregate_failures do
        _, stderr, status = result
        expect([status.exitstatus, cmd.children.map { |file| file.basename.to_s }.sort, saved.file?,
                prefix.glob(".homebrew-pkg-backup.*/.git/index.lock").size,
                prefix.glob(".homebrew-pkg-backup.*/live.git/index.lock").size])
          .to eq([0, %w[notes.local personal.local], true, 1, 1]), stderr
        expect(git("-C", cmd, "check-ignore", "notes.local", "personal.local").lines(chomp: true))
          .to eq(%w[notes.local personal.local])
      end
    end

    test_each(%w[.homebrew-pkg-previous.git/info/exclude local.ignore]) do |path|
      context "when it cannot read #{path}" do
        before do
          previous_git "config", "core.excludesFile", path if path == "local.ignore"
          (prefix/path).write "notes.local\n"
          (prefix/path).chmod(0000)
          (prefix/".homebrew-pkg-previous.git/index.lock").write ""
          (prefix/"Library").mkpath
          (prefix/"Library/notes.local").write "keep"
        end

        it "leaves untracked files in place" do
          _, stderr, status = result
          expect([status.exitstatus, (prefix/"Library/notes.local").file?, git("-C", prefix, "describe", "--tags")])
            .to eq([0, true, "1.0.1"]), stderr
        end
      end
    end

    context "with a custom Git configuration and index" do
      sig { returns(Pathname) }
      let(:index) { test_root/"caller.index" }

      before do
        config = write_test_file(test_root/"git/config", "[commit]\n\tgpgSign = true\n[gpg]\n\tprogram = false\n")
        ENV.delete("GIT_CONFIG_GLOBAL")
        ENV["XDG_CONFIG_HOME"] = test_root.to_s
        ENV["GIT_CONFIG_SYSTEM"] = config.to_s
        ENV["GIT_CONFIG_NOSYSTEM"] = "0"

        ENV["GIT_INDEX_FILE"] = index.to_s
        (origin/"notes").write "fixture"
      end

      it "isolates fixture commits from the caller's settings" do
        git "-C", origin, "add", "-f", "notes"
        git "-C", origin, "commit", "-qm", "fixture"

        expect([index.exist?, ENV.fetch("GIT_INDEX_FILE")]).to eq([false, index.to_s])
      end
    end

    test_each([".config/git/ignore", "personal ignores"].product([false, true])) do |(path, replace)|
      context "with #{path} and repository replacement #{replace}" do
        before do
          write_test_file(test_root/path, "personal.local\n")
          if path == "personal ignores"
            git "config", "--file", test_root/".gitconfig", "core.excludesFile", "~/#{path}"
          end
          (prefix/".homebrew-pkg-previous.git/index.lock").write "" if replace
          (prefix/"Library").mkpath
          FileUtils.touch [prefix/"Library/personal.local", prefix/"Library/scratch.local"]
        end

        it "honours the install user's ignore file" do
          _, stderr, status = result
          expect([status.exitstatus, prefix.glob("Library/*.local"), prefix.glob(".homebrew-pkg-backup.*").any?])
            .to eq([0, [prefix/"Library/personal.local"], replace]), stderr
        end

        it "does not save the user's excludes file in the repository" do
          result
          expect(git("-C", prefix, "config", "--local", "--name-only", "--list").lines(chomp: true))
            .not_to include("core.excludesfile")
        end
      end
    end

    context "with an inaccessible configured excludes path" do
      sig { returns(Pathname) }
      def private_dir = test_root/"private"

      sig { returns(Pathname) }
      let(:ignore) { private_dir/"ignore" }

      before do
        private_dir.mkpath

        ignore.write "personal.local\n"
        previous_git "config", "core.excludesFile", ignore
        private_dir.chmod(0000)
        (prefix/".homebrew-pkg-previous.git/index.lock").write ""
        (prefix/"Library").mkpath
        (prefix/"Library/personal.local").write "keep"
      end

      after { private_dir.chmod(0700) }

      it "reports the path and skips cleanup" do
        _, stderr, status = result
        expect([status.exitstatus, stderr.include?(ignore.to_s), (prefix/"Library/personal.local").file?])
          .to eq([0, true, true]), stderr
      end
    end

    context "with an incomplete clean" do
      sig { returns(Pathname) }
      let(:private_dir) { prefix/"Library/private" }

      before do
        private_dir.mkpath
        (private_dir/"notes").write "keep"
        private_dir.chmod(0555)
        (prefix/".homebrew-pkg-previous.git/index.lock").write ""
      end

      after { private_dir.chmod(0755) }

      it "finishes replacing Git and seeding the cache" do
        _, stderr, status = result
        expect([status.exitstatus, stderr.include?("Library/private"), (private_dir/"notes").file?,
                (prefix/".git/index.lock").exist?, prefix.glob(".homebrew-pkg-backup.*/.git/index.lock").size,
                (test_root/"Library/Caches/Homebrew/api/formula.json").file?])
          .to eq([0, true, true, false, 1, true]), stderr
      end
    end

    context "with a concurrent branch switch" do
      before do
        previous_git "checkout", "--force", "local-work"
        (prefix/".gitignore").append_lines "# local-work"
        previous_git "commit", "-qam", "local ignore"
        previous_git "checkout", "--force", "stable"
        (prefix/".gitignore").append_lines "# before upgrade"
        FileUtils.cp(prefix/".gitignore", test_root/"before-upgrade")
        (test_root/"Developer Tools/usr/bin/git").write <<~SH
          #!/bin/bash
          set -e
          if [[ " $* " == *" -C . "* && ( " $* " == *" read-tree "* || " $* " == *" checkout "* ) ]]; then
            cmp "#{prefix}/.gitignore" "#{test_root}/before-upgrade"
            #{git_command} -C "#{prefix}" checkout --force local-work
            echo switched >> "#{commands}"
          fi
          exec #{git_command} "$@"
        SH
      end

      it "publishes a consistent release checkout", :aggregate_failures do
        _, stderr, status = result
        expect(commands.read.lines(chomp: true)).to include("switched")
        expect([status.exitstatus, git("-C", prefix, "branch", "--show-current"),
                git("-C", prefix, "rev-parse", "HEAD"), git("-C", prefix, "status", "--porcelain"),
                (prefix/".gitignore").read])
          .to eq([0, "stable", git("-C", origin, "rev-parse", "1.0.1"), "", (origin/".gitignore").read]), stderr
      end
    end

    it "preserves the original branch when stable points to another branch" do
      previous_git "symbolic-ref", "refs/heads/stable", "refs/heads/local-work"
      original = previous_git "rev-parse", "local-work"

      _, stderr, status = result
      backup = prefix.glob(".homebrew-pkg-backup.*/.git").fetch(0)
      expect([status.exitstatus, git("--git-dir", backup, "rev-parse", "local-work"),
              git("-C", prefix, "describe", "--tags", "--exact-match")]).to eq([0, original, "1.0.1"]), stderr
    end

    context "when the release fetch stalls" do
      sig { returns(TCPServer) }
      subject(:server) { TCPServer.new("127.0.0.1", 0) }

      sig { returns(Thread) }
      let!(:watchdog) do
        git "-C", payload, "commit", "--allow-empty", "-qm", "untagged package"
        git "-C", payload, "remote", "set-url", "origin", "http://127.0.0.1:#{server.local_address.ip_port}"
        # Release a stuck fetch even if Git stops enforcing its low-speed timeout.
        Thread.new do
          sleep 15
          server.close
        end
      end

      after do
        watchdog.kill
        server.close
      end

      it "falls back to the untagged packaged commit", :aggregate_failures do
        packaged = git("-C", payload, "rev-parse", "HEAD")
        _, stderr, status = result
        expect(stderr).to match(/operation too slow/i)
        expect([status.exitstatus, git("-C", prefix, "rev-parse", "stable")]).to eq([0, packaged]), stderr
      end
    end

    context "with a corrupt blob on a local branch" do
      sig { returns(String) }
      let(:blob) do
        previous_git "symbolic-ref", "HEAD", "refs/heads/local-work"
        (prefix/"notes").write "local notes"
        previous_git "add", "-f", prefix/"notes"
        previous_git "commit", "-qm", "local notes"
        previous_git "rev-parse", "local-work:notes"
      end

      before do
        object = prefix/".homebrew-pkg-previous.git/objects/#{blob[0, 2]}/#{blob[2..]}"
        object.chmod(0644)
        object.binwrite("corrupt")
      end

      it "backs up the branch and installs a healthy repository" do
        _, stderr, status = result
        expect([status.exitstatus, prefix.glob(".homebrew-pkg-backup.*/.git/objects/#{blob[0, 2]}/#{blob[2..]}").size,
                git("-C", prefix, "fsck", "--full", "--no-dangling")]).to eq([0, 1, ""]), stderr
      end
    end

    context "when updating the index fails" do
      sig { returns(Pathname) }
      subject(:backup) { prefix.glob(".homebrew-pkg-backup.*/.git").fetch(0) }

      sig { returns([String, String]) }
      let!(:snapshot) do
        previous_git "symbolic-ref", "HEAD", "refs/heads/local-work"
        [previous_git("show-ref", "--head"), (previous/"index").binread || raise("Missing Git index")]
      end

      sig { returns(Pathname) }
      def previous = prefix/".homebrew-pkg-previous.git"

      before do
        (previous/"index.lock").write ""
        # The local transfer starts after the installer has copied its recovery snapshot.
        (test_root/"Developer Tools/usr/bin/git").write <<~SH
          #!/bin/bash
          set -e
          if [[ " $* " == *" fetch-pack "* ]]; then
            commit=$(#{git_command} -C "#{prefix}" -c user.name=test -c user.email=test@example.org \\
              commit-tree 'local-work^{tree}' -p local-work -m concurrent)
            #{git_command} -C "#{prefix}" update-ref refs/heads/during-upgrade "$commit"
          fi
          exec #{git_command} "$@"
        SH
      end

      sig { returns(Pathname) }
      def live = backup.parent/"live.git"

      it "preserves the original refs, HEAD and index", :aggregate_failures do
        stdout, stderr, status = result
        expect(stdout).to include(backup.to_s, live.to_s)
        expect(git("--git-dir", live, "log", "-1", "--format=%s", "during-upgrade")).to eq("concurrent")
        expect([status.exitstatus, git("--git-dir", backup, "show-ref", "--head"),
                git("--git-dir", backup, "symbolic-ref", "HEAD"), (backup/"index").binread,
                git("-C", prefix, "describe", "--tags", "--exact-match")])
          .to eq([0, snapshot.first, "refs/heads/local-work", snapshot.last, "1.0.1"]), stderr
      end
    end

    it "keeps damaged metadata for recovery and installs a working repository" do
      FileUtils.rm_f (prefix/".homebrew-pkg-previous.git/objects/pack").glob("*.pack")

      _, stderr, status = result
      expect([status.exitstatus, prefix.glob(".homebrew-pkg-backup.*/.git/refs/heads/local-work").size,
              git("-C", prefix, "describe", "--tags", "--exact-match"), git("-C", prefix, "fsck", "--no-dangling")])
        .to eq([0, 1, "1.0.1", ""]), stderr
    end

    context "with locked prefix and cache files" do
      sig { returns(Pathname) }
      def cache = test_root/"Library/Caches/Homebrew"

      sig { returns(T::Array[Pathname]) }
      let(:files) { [prefix/"locked-prefix-file", cache/"locked-cache-file"] }

      before do
        cache.mkpath
        FileUtils.touch files
        FileUtils.chmod(0666, files)
        Utils.safe_popen_read("/usr/bin/chflags", "uchg", *files)
      end

      after { Utils.safe_popen_read("/usr/bin/chflags", "nouchg", *files) }

      it "reports permission failures and completes the upgrade", :aggregate_failures,
         :needs_mac_tools, :needs_macos do
        _, stderr, status = result
        expect(stderr).to include("locked-prefix-file", "locked-cache-file")
        expect([status.exitstatus, git("-C", prefix, "describe", "--tags", "--exact-match"),
                (cache/"api/formula.json").file?, payload.exist?]).to eq([0, "1.0.1", true, false]), stderr
      end
    end
  end

  it "rejects another account's installation before changing ownership" do
    expect([result("preinstall", prefix_uid: Process.uid + 1).last.exitstatus,
            result(prefix_uid: Process.uid + 1).last.exitstatus, commands.read]).to eq([1, 1, ""])
  end

  it "rejects a populated root-owned prefix before changing ownership or moving Git" do
    (prefix/".git").mkpath

    expect([result("preinstall", prefix_uid: 0).last.exitstatus, result(prefix_uid: 0).last.exitstatus,
            (prefix/".git").directory?, commands.read])
      .to eq([1, 1, true, ""])
  end

  it "accepts an empty root-owned prefix" do
    (prefix/"bin").rmdir

    expect([result("preinstall", prefix_uid: 0).last.exitstatus,
            commands.read.lines.first]).to eq([0, "chown pkg-user:admin .\n"])
  end

  test_each(%w[bin Library/Homebrew]) do |directory|
    context "with an unwritable #{directory}" do
      before { (prefix/".git").mkpath }

      it "reports the directory before moving Git out of the prefix" do
        destination = prefix/directory
        destination.mkpath
        destination.chmod(0555)

        _, stderr, status = result("preinstall")
        expect([status.exitstatus, stderr.include?(destination.to_s),
                (prefix/".git").directory?]).to eq([1, true, true])
      end
    end
  end

  it "requires a protected prefix parent before changing ownership" do
    expect([result("preinstall", parent_mode: "drwxrwxr-x").last.exitstatus,
            result(parent_mode: "drwxrwxr-x").last.exitstatus, commands.read]).to eq([1, 1, ""])
  end

  it "runs Git as the install user after setting ownership" do
    ENV["PKG_TEST_INHERITED"] = "discard"
    _, stderr, status = result
    log = commands.read.lines(chomp: true)

    expect([status.exitstatus, stderr, log.map { |line| line.split.first }, log.first, log.last])
      .to eq([0, "", %w[chown sudo fetch], "chown pkg-user:admin .", "fetch https unset"])
  end

  context "when developer tools are not installed" do
    it "reinstalls identical Git metadata without creating a backup" do
      FileUtils.cp_r payload/".git", prefix/".git"
      _, stderr, status = result(developer_tools: false)

      expect([status.exitstatus, stderr, (prefix/".git/HEAD").read, prefix.glob(".homebrew-pkg-backup.*")])
        .to eq([0, "", "ref: refs/heads/stable\n", []])
    end

    it "installs and seeds the API cache without invoking Git" do
      _, stderr, status = result(developer_tools: false)

      expect([status.exitstatus, stderr, (test_root/"Library/Caches/Homebrew/api/formula.json").file?]).to eq([
        0, "", true
      ])
    end
  end

  context "when sudo is unavailable" do
    it "runs Git and seeds the cache through login as the install user" do
      _, stderr, status = result(sudo_available: false)

      expect([
        status.exitstatus, stderr,
        commands.read.lines(chomp: true).grep(/^login /),
        (test_root/"Library/Caches/Homebrew/api/formula.json").file?
      ]).to eq([0, "", ["login -f -l -q pkg-user"], true])
    end

    context "when Git fails" do
      sig { returns(Integer) }
      let(:git_exit_status) { 42 }

      it "fails before seeding the cache" do
        _, _, status = result(sudo_available: false)

        expect([status.exitstatus, (test_root/"Library/Caches/Homebrew/api").exist?]).to eq([42, false])
      end
    end

    context "when developer tools are also unavailable" do
      it "installs and seeds the API cache" do
        _, stderr, status = result(sudo_available: false, developer_tools: false)

        expect([status.exitstatus, stderr, (test_root/"Library/Caches/Homebrew/api/formula.json").file?]).to eq([
          0, "", true
        ])
      end
    end

    context "when the caller is not root" do
      it "rejects account switching" do
        _, stderr, status = result(sudo_available: false, caller_uid: 502)

        expect([status.exitstatus, stderr, commands.read]).to eq([
          1, "Switching to the Homebrew installation user without sudo requires root.\n", ""
        ])
      end
    end
  end

  context "when xcode-select points to the root directory" do
    it "does not invoke the system Git stub" do
      result(developer_dir: "/")

      expect(commands.read).not_to include("/usr/bin/git")
    end
  end

  context "when the install user has UID 0" do
    it "rejects the account before changing ownership or running Git" do
      _, stderr, status = result(install_uid: 0)

      expect([status.exitstatus, stderr.lines.last, commands.read]).to eq([
        1, "A non-root Homebrew installation user is required.\n", ""
      ])
    end
  end

  context "when the install user is not an administrator" do
    it "leaves group-writable custom installations without a management launcher" do
      _, stderr, status = result(install_groups: "brew-users", primary_group: "brew-users")
      expect([status.exitstatus, (test_root/"launcher-owners").exist?]).to eq([0, false]), stderr
    end

    it "uses the install user's custom primary group" do
      result(install_groups: "brew-users other-group", primary_group: "brew-users")

      expect([commands.read.lines.first, (prefix/"bin").stat.mode & 0777])
        .to eq(["chown pkg-user:brew-users .\n", 0775])
    end
  end

  context "when the install user's primary group is staff" do
    sig { returns([T.nilable(Integer), String, T::Boolean]) }
    def install_with_writable_cache
      cache = test_root/"Library/Caches/Homebrew"
      stage_payload
      cache.mkpath
      (cache/"existing").write "cached"
      FileUtils.chmod_R(0777, prefix)
      FileUtils.chmod_R(0777, cache)
      _, stderr, status = result(install_groups: "staff")
      writable = [prefix, cache].flat_map { |root| root.find.to_a }.any? { |path| path.stat.mode.anybits?(0022) }
      [status.exitstatus, stderr, writable]
    end

    it "removes group and other write permissions on installation and reinstallation", :aggregate_failures do
      (prefix/"bin/brew").write "brew"
      expect(install_with_writable_cache).to eq([0, "", false])
      expect(install_with_writable_cache).to eq([0, "", false])
    end

    test_each([
      [true, "077", "000"],
      [true, "000", "077"],
      [false, "077", "000"],
      [false, "000", "077"],
    ]) do |(sudo, parent_mask, child_mask)|
      it "preserves stricter umasks with #{[sudo, parent_mask, child_mask]}" do
        _, stderr, status = result(install_groups: "staff", sudo_available: sudo, initial_umask: parent_mask,
                                   child_umask: child_mask)

        expect([status.exitstatus, stderr, (test_root/"Library/Caches/Homebrew").stat.mode & 0777])
          .to eq([0, "", 0700])
      end
    end

    context "when the user is also an administrator" do
      it "retains group write access and removes world write access on reinstall" do
        prefix.chmod(0777)
        (prefix/"bin").chmod(0777)
        (test_root/"Library/Caches/Homebrew").mkpath
        (test_root/"Library/Caches/Homebrew").chmod(0777)
        result(install_groups: "staff admin")

        expect([(prefix/"bin").stat.mode & 0777, (test_root/"Library/Caches/Homebrew").stat.mode & 0777])
          .to eq([0775, 0775])
      end
    end
  end
end
