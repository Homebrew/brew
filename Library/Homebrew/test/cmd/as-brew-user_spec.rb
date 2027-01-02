# typed: true
# frozen_string_literal: true

require "open3"
require "cmd/shared_examples/args_parse"
require "cmd/shared_examples/as_user"
require "cmd/as-brew-user"

RSpec.describe Homebrew::Cmd::AsBrewUser do
  let(:as_brew_user_script) { HOMEBREW_LIBRARY_PATH/"cmd/as-brew-user.sh" }
  let(:test_root) { mktmpdir }
  let(:macos_env) do
    {
      "HOMEBREW_BREW_FILE" => "brew",
      "HOMEBREW_LIBRARY"   => HOMEBREW_LIBRARY_PATH.parent.to_s,
      "HOMEBREW_MACOS"     => "1",
    }
  end

  sig { params(script: String, env: T::Hash[String, String]).returns([String, String, Process::Status]) }
  def run_as_brew_user_shell(script, env = {})
    Bundler.with_unbundled_env do
      Open3.capture3(env, "/bin/bash", "-c", script)
    end
  end

  it_behaves_like "parseable arguments"
  it_behaves_like "a documented command", "as-brew-user", shell: true
  it_behaves_like "switching users without sudo", "as-brew-user"
  it_behaves_like "switching users without sudo", "as-brew-user" do
    let(:macos) { false }
  end

  it "checks the registered account name and UID when resolving the launcher's home" do
    stdout, = run_as_brew_user_shell(<<~SH)
      source "#{HOMEBREW_LIBRARY_PATH}/utils/macos_user.sh"
      id() { echo 'brewer:*:503:20::0:0:Brewer:/Users/brewer:/bin/zsh'; }
      homebrew-user-home brewer 503
      homebrew-user-home former 503
      homebrew-user-home brewer 501
    SH
    expect(stdout).to eq("/Users/brewer\n")
  end

  it "selects the prefix owner instead of the console user" do
    stdout, = run_as_brew_user_shell(
      <<~SH,
        source "#{as_brew_user_script}"
        stat() { [[ "$*" == '-L -f %Su /opt/homebrew' ]] && echo brewer; }
        id() {
          [[ "$1" == -un ]] && { echo operator; return; }
          printf 'brewer:*:503:20::0:0:Brewer:#{test_root}:/bin/zsh\\n'
        }
        sudo() { printf '%s\\n' "$1 $2 $3"; }
        homebrew-as-brew-user upgrade
      SH
      macos_env.merge("HOMEBREW_PREFIX" => "/opt/homebrew"),
    )

    expect(stdout).to eq("-H -u brewer\n")
  end

  it "runs directly as the prefix owner without sudo" do
    brew_file = test_root/"brew"
    brew_file.write <<~SH
      #!/bin/bash
      printf '%s\\n' "$USER|$HOME|$PWD|$*|$HOMEBREW_NO_SUDO|$SUDO_USER|$HOMEBREW_SUDO_THROUGH_SUDO_USER"
    SH
    brew_file.chmod(0755)
    expect([["1", "operator", "1"], ["", "", "1"], ["", "", ""]].map do |no_sudo, sudo_user, sudo_setting|
      run_as_brew_user_shell(
        <<~SH,
          source "#{as_brew_user_script}"
          stat() { echo brewer; }
          id() {
            [[ "$1" == -un ]] && { echo brewer; return; }
            printf 'brewer:*:503:20::0:0:Brewer:#{test_root}:/bin/zsh\\n'
          }
          sudo() { echo unexpected-sudo; exit 1; }
          homebrew-as-brew-user list
        SH
        macos_env.merge("HOMEBREW_PREFIX" => "/opt/homebrew", "HOMEBREW_NO_SUDO" => no_sudo,
                        "HOMEBREW_SUDO_USER" => sudo_user, "HOMEBREW_SUDO_THROUGH_SUDO_USER" => sudo_setting,
                        "HOMEBREW_BREW_FILE" => brew_file.to_s),
      ).first
    end).to eq([
      "brewer|#{test_root}|#{Dir.pwd}|list|1|operator|1\n",
      "brewer|#{test_root}|#{Dir.pwd}|list||brewer|1\n",
      "brewer|#{test_root}|#{Dir.pwd}|list|||\n",
    ])
  end

  it "rejects a root-owned prefix" do
    _, stderr, = run_as_brew_user_shell(
      <<~SH,
        source "#{as_brew_user_script}"
        stat() { echo root; }
        homebrew-as-brew-user install wget
      SH
      macos_env.merge("HOMEBREW_PREFIX" => "/opt/homebrew"),
    )

    expect(stderr).to include("The Homebrew prefix owner must not be root.")
  end

  it "preserves relative paths and gives the owner a clean Homebrew PATH" do
    brew_file = test_root/"brew"
    brew_file.write "#!/bin/bash\nprintf '%s\\n' \"$PWD\" \"$PATH\" \"$@\"\n"
    brew_file.chmod(0755)
    stdout, = run_as_brew_user_shell(
      <<~SH,
        source "#{as_brew_user_script}"
        stat() { echo brewer; }
        id() {
          [[ "$1" == -un ]] && { echo operator; return; }
          printf 'brewer:*:503:20::0:0:Brewer:#{test_root}:/bin/zsh\\n'
        }
        sudo() { shift 3; "$@"; }
        homebrew-as-brew-user bundle --file ./Brewfile
      SH
      macos_env.merge("HOMEBREW_PREFIX" => "/opt/homebrew", "HOMEBREW_BREW_FILE" => brew_file.to_s),
    )

    expect(stdout.lines(chomp: true)).to eq([
      Dir.pwd, "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/bin:/bin:/usr/sbin:/sbin", "bundle", "--file", "./Brewfile"
    ])
  end

  it "selects the prefix owner on Linux" do
    stdout, = run_as_brew_user_shell(
      <<~SH,
        source "#{as_brew_user_script}"
        stat() { [[ "$*" == '-L -c %U /home/linuxbrew/.linuxbrew' ]] && echo brewer; }
        id() { echo operator; }
        getent() { printf 'brewer:x:1001:1001:Brewer:#{test_root}:/bin/bash\\n'; }
        sudo() { printf '%s\\n' "$1 $2 $3"; }
        homebrew-as-brew-user upgrade
      SH
      macos_env.merge("HOMEBREW_MACOS" => "", "HOMEBREW_PREFIX" => "/home/linuxbrew/.linuxbrew"),
    )

    expect(stdout).to eq("-H -u brewer\n")
  end

  it "routes sudo back to the caller for a managed installation" do
    (test_root/"etc/homebrew").mkpath
    (test_root/"etc/homebrew/as-brew-user.env").write("HOMEBREW_SUDO_THROUGH_SUDO_USER=1\n")
    stdout, = run_as_brew_user_shell(
      <<~SH,
        source "#{as_brew_user_script}"
        stat() { echo brewer; }
        id() { echo operator; }
        getent() { echo 'brewer:x:503:1234:Brewer:#{test_root}:/bin/false'; }
        sudo() { printf '%s\\n' "$@"; }
        homebrew-as-brew-user install --cask example
      SH
      macos_env.merge("HOMEBREW_MACOS" => "", "HOMEBREW_PREFIX" => test_root.to_s,
                      "HOMEBREW_SUDO_THROUGH_SUDO_USER" => "", "HOMEBREW_SUDO_USER" => "untrusted"),
    )
    expect(stdout.lines(chomp: true)).to include("SUDO_USER=operator", "HOMEBREW_SUDO_THROUGH_SUDO_USER=1")
  end

  it "refuses to switch accounts when sudo is disabled" do
    stdout, stderr, = run_as_brew_user_shell(
      <<~SH,
        source "#{as_brew_user_script}"
        stat() { echo brewer; }
        id() {
          [[ "$1" == -un ]] && { echo operator; return; }
          printf 'brewer:*:503:20::0:0:Brewer:#{test_root}:/bin/zsh\\n'
        }
        sudo() { echo unexpected-sudo; }
        homebrew-as-brew-user upgrade
      SH
      macos_env.merge("HOMEBREW_PREFIX" => "/opt/homebrew", "HOMEBREW_NO_SUDO" => "1"),
    )

    expect([stdout, stderr]).to eq([
      "",
      "Error: Cannot switch to brewer with sudo disabled. Log in as brewer instead.\n",
    ])
  end
end
