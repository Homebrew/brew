# typed: true
# frozen_string_literal: true

require "open3"

require "cmd/shared_examples/args_parse"
require "cmd/shared_examples/as_user"
require "cmd/as-console-user"

RSpec.describe Homebrew::Cmd::AsConsoleUser do
  def as_console_user_script = HOMEBREW_LIBRARY_PATH/"cmd/as-console-user.sh"
  def repository_root = HOMEBREW_LIBRARY_PATH.parent.parent
  let(:test_root) { mktmpdir }

  let(:macos_env) do
    {
      "HOMEBREW_BREW_FILE" => "brew",
      "HOMEBREW_LIBRARY"   => (repository_root/"Library").to_s,
      "HOMEBREW_MACOS"     => "1",
    }
  end

  def macos_user_script = repository_root/"Library/Homebrew/utils/macos_user.sh"

  it_behaves_like "parseable arguments"
  it_behaves_like "a documented command", "as-console-user", shell: true
  it_behaves_like "switching users without sudo", "as-console-user"

  def run_as_console_user_shell(script, env = {})
    Bundler.with_unbundled_env do
      Open3.capture3(env, "/bin/bash", "-c", script)
    end
  end

  it "prints help and fails when no command is provided" do
    stdout, stderr, status = run_as_console_user_shell(
      <<~SH,
        source "#{as_console_user_script}"
        brew() { printf '%s\\n' "$*" >&2; }
        homebrew-as-console-user
      SH
      "HOMEBREW_BREW_FILE" => "brew",
      "HOMEBREW_LIBRARY"   => (repository_root/"Library").to_s,
    )

    expect([status.exitstatus, stdout, stderr]).to match([1, be_empty, "help as-console-user\n"])
  end

  context "with a root console user" do
    let(:command_result) do
      run_as_console_user_shell(
        <<~SH,
          source "#{as_console_user_script}"
          odie() { echo "Error: $*" >&2; exit 1; }
          stat() { printf 'root\\n'; }
          homebrew-as-console-user install wget
        SH
        macos_env,
      )
    end

    it "rejects the user", :aggregate_failures do
      stdout, stderr, status = command_result
      expect(status.exitstatus).to eq 1
      expect(stdout).to be_empty
      expect(stderr).to eq("Error: No supported macOS console user is logged in.\n")
    end
  end

  context "with a loginwindow console user" do
    let(:command_result) do
      run_as_console_user_shell(
        <<~SH,
          source "#{as_console_user_script}"
          odie() { echo "Error: $*" >&2; exit 1; }
          stat() { printf 'loginwindow\\n'; }
          homebrew-as-console-user install wget
        SH
        macos_env,
      )
    end

    it "rejects the user", :aggregate_failures do
      stdout, stderr, status = command_result
      expect(status.exitstatus).to eq 1
      expect(stdout).to be_empty
      expect(stderr).to eq("Error: No supported macOS console user is logged in.\n")
    end
  end

  context "with a non-macOS system" do
    let(:command_result) do
      run_as_console_user_shell(
        <<~SH,
          source "#{as_console_user_script}"
          odie() { echo "Error: $*" >&2; exit 1; }
          homebrew-as-console-user install wget
        SH
        "HOMEBREW_BREW_FILE" => "brew",
        "HOMEBREW_LIBRARY"   => (repository_root/"Library").to_s,
      )
    end

    it "rejects the platform", :aggregate_failures do
      stdout, stderr, status = command_result
      expect(status.exitstatus).to eq 1
      expect(stdout).to be_empty
      expect(stderr).to eq("Error: `brew as-console-user` is only supported on macOS.\n")
    end
  end

  it "rejects an invalid exit status from login" do
    _, _, status = run_as_console_user_shell <<~SH
      source "#{macos_user_script}"
      chown() { :; }
      login() { printf '256\\n' >"$9"; }
      homebrew-login brewer true
    SH

    expect(status.exitstatus).to eq 1
  end

  context "with a package user plist" do
    let(:homebrew_pkg_user_plist) { test_root/".homebrew_pkg_user.plist" }

    before { homebrew_pkg_user_plist.write "plist" }

    it "prefers the package user over the console user" do
      stdout, stderr, status = run_as_console_user_shell(
        <<~SH,
          source "#{macos_user_script}"
          plutil() { printf 'munki\\n'; }
          stat() { printf 'Regular File 0 600 1\\n'; }
          ls() { printf -- '-rw------- 1 root wheel 0 x\\n'; }
          homebrew-package-user
        SH
        "HOMEBREW_PKG_USER_PLIST" => homebrew_pkg_user_plist.to_s,
      )

      expect([status.success?, stdout, stderr]).to match([be(true), "munki\n", be_empty])
    end
  end

  context "with a hard-linked package user plist" do
    let(:plist) { test_root/"user.plist" }

    before { plist.write "plist" }

    it "requires a single link" do
      stdout, _, status = run_as_console_user_shell(
        <<~SH,
          source "#{macos_user_script}"
          homebrew-console-user() { return 1; }
          stat() { echo 'Regular File 0 600 2'; }
          ls() { echo '-rw------- 2 root wheel'; }
          plutil() { echo managing-user; }
          homebrew-package-user
        SH
        "HOMEBREW_PKG_USER_PLIST" => plist.to_s,
      )

      expect([status.exitstatus, stdout]).to eq([1, ""])
    end
  end

  context "with a root-owned plist carrying extended attributes" do
    let(:homebrew_pkg_user_plist) { test_root/".homebrew_pkg_user.plist" }

    before { homebrew_pkg_user_plist.write "plist" }

    it "honours the plist" do
      stdout, stderr, status = run_as_console_user_shell(
        <<~SH,
          source "#{macos_user_script}"
          plutil() { printf 'munki\\n'; }
          stat() { printf 'Regular File 0 600 1\\n'; }
          ls() { printf -- '-rw-------@ 1 root wheel 0 x\\n'; }
          homebrew-package-user
        SH
        "HOMEBREW_PKG_USER_PLIST" => homebrew_pkg_user_plist.to_s,
      )

      expect([status.success?, stdout, stderr]).to match([be(true), "munki\n", be_empty])
    end
  end

  context "with a package user plist owned by a non-root user" do
    let(:homebrew_pkg_user_plist) { test_root/".homebrew_pkg_user.plist" }

    before { homebrew_pkg_user_plist.write "plist" }

    it "ignores the plist" do
      stdout, stderr, status = run_as_console_user_shell(
        <<~SH,
          source "#{macos_user_script}"
          plutil() { printf 'attacker\\n'; }
          stat() { case "$*" in *"/dev/console") printf 'root\\n';; *) printf 'Regular File 502 600 1\\n';; esac; }
          ls() { printf -- '-rw------- 1 attacker staff 0 x\\n'; }
          homebrew-package-user
        SH
        "HOMEBREW_PKG_USER_PLIST" => homebrew_pkg_user_plist.to_s,
      )

      expect([status.exitstatus, stdout, stderr]).to match([1, be_empty, be_empty])
    end
  end

  context "with loose permissions" do
    let(:homebrew_pkg_user_plist) { test_root/".homebrew_pkg_user.plist" }

    before { homebrew_pkg_user_plist.write "plist" }

    it "ignores a package user plist" do
      stdout, stderr, status = run_as_console_user_shell(
        <<~SH,
          source "#{macos_user_script}"
          plutil() { printf 'attacker\\n'; }
          stat() { case "$*" in *"/dev/console") printf 'root\\n';; *) printf 'Regular File 0 644 1\\n';; esac; }
          ls() { printf -- '-rw-rw-rw- 1 root wheel 0 x\\n'; }
          homebrew-package-user
        SH
        "HOMEBREW_PKG_USER_PLIST" => homebrew_pkg_user_plist.to_s,
      )

      expect([status.exitstatus, stdout, stderr]).to match([1, be_empty, be_empty])
    end
  end

  context "with a package user plist carrying an ACL" do
    let(:homebrew_pkg_user_plist) { test_root/".homebrew_pkg_user.plist" }

    before { homebrew_pkg_user_plist.write "plist" }

    it "ignores the plist" do
      stdout, stderr, status = run_as_console_user_shell(
        <<~SH,
          source "#{macos_user_script}"
          plutil() { printf 'attacker\\n'; }
          stat() { case "$*" in *"/dev/console") printf 'root\\n';; *) printf 'Regular File 0 600 1\\n';; esac; }
          ls() { printf -- '-rw-------@ 1 root wheel 0 x\\n 0: group:everyone deny delete\\n'; }
          homebrew-package-user
        SH
        "HOMEBREW_PKG_USER_PLIST" => homebrew_pkg_user_plist.to_s,
      )

      expect([status.exitstatus, stdout, stderr]).to match([1, be_empty, be_empty])
    end
  end

  context "with a symlinked package user plist" do
    let(:homebrew_pkg_user_plist) { test_root/".homebrew_pkg_user.plist" }

    before do
      homebrew_pkg_user_target = test_root/"target.plist"
      homebrew_pkg_user_target.write "plist"

      FileUtils.ln_s homebrew_pkg_user_target, homebrew_pkg_user_plist
    end

    it "ignores the plist" do
      stdout, stderr, status = run_as_console_user_shell(
        <<~SH,
          source "#{macos_user_script}"
          plutil() { printf 'attacker\\n'; }
          stat() { case "$*" in *"/dev/console") printf 'root\\n';; *) printf 'root\\n';; esac; }
          ls() { printf -- '-rw------- 1 root wheel 0 x\\n'; }
          homebrew-package-user
        SH
        "HOMEBREW_PKG_USER_PLIST" => homebrew_pkg_user_plist.to_s,
      )

      expect([status.exitstatus, stdout, stderr]).to match([1, be_empty, be_empty])
    end
  end

  it "falls back to the console user without a package user plist" do
    stdout, stderr, status = run_as_console_user_shell <<~SH
      source "#{macos_user_script}"
      stat() { printf 'mike\\n'; }
      homebrew-package-user
    SH

    expect([status.success?, stdout, stderr]).to match([be(true), "mike\n", be_empty])
  end

  it "rejects package user lookup without a package user or console user" do
    stdout, stderr, status = run_as_console_user_shell <<~SH
      source "#{macos_user_script}"
      stat() { printf 'root\\n'; }
      homebrew-package-user
    SH

    expect([status.exitstatus, stdout, stderr]).to match([1, be_empty, be_empty])
  end

  context "with a nested brew command" do
    let(:args_file) { test_root/"sudo-args.txt" }

    let(:console_home) { test_root/"console-home" }

    let(:command_result) do
      run_as_console_user_shell(
        <<~SH,
          source "#{as_console_user_script}"
          odie() { echo "Error: $*" >&2; exit 1; }
          stat() { printf 'mike\\n'; }
          id() {
            [[ "$1" == -un ]] && { echo operator; return; }
            printf 'mike:*:501:20::0:0:Mike:#{console_home}:/bin/zsh\\n'
          }
          sudo() {
            printf 'cwd=%s\\n' "$PWD" > "#{args_file}"
            printf '%s\\n' "$@" >> "#{args_file}"
            return 42
          }
          homebrew-as-console-user upgrade git --minimum-version=2.50.1
        SH
        macos_env.merge("HOMEBREW_BREW_FILE" => "/opt/homebrew/bin/brew", "HOMEBREW_SUDO_USER" => ""),
      )
    end

    before { console_home.mkpath }

    it "dispatches as the console user", :aggregate_failures do
      stdout, stderr, status = command_result
      expect(status.exitstatus).to eq 42
      expect(stdout).to be_empty
      expect(stderr).to be_empty
      expect(args_file.read).to eq <<~EOS
        cwd=#{Dir.pwd}
        -H
        -u
        mike
        /usr/bin/env
        -i
        HOME=#{console_home}
        USER=mike
        LOGNAME=mike
        PWD=#{Dir.pwd}
        PATH=/usr/bin:/bin:/usr/sbin:/sbin
        SUDO_USER=operator
        /opt/homebrew/bin/brew
        upgrade
        git
        --minimum-version=2.50.1
      EOS
    end
  end

  context "when sudo is available" do
    before { ENV.delete("HOMEBREW_NO_SUDO") }

    it "preserves sudo for the console command" do
      stdout, = run_as_console_user_shell(
        <<~SH,
          source "#{as_console_user_script}"
          stat() { echo brewer; }
          id() {
            [[ "$1" == -un ]] && { echo brewer; return; }
            printf 'brewer:*:503:20::0:0:Brewer:#{test_root}:/bin/zsh\\n'
          }
          sudo() { printf '%s\\n' "$1 $2 $3"; }
          homebrew-as-console-user list
        SH
        macos_env,
      )

      expect(stdout).to eq("-H -u brewer\n")
    end
  end
end
