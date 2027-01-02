# typed: true
# frozen_string_literal: true

require "utils/shell"

RSpec.describe Utils::Shell do
  describe "::interactive" do
    it "starts an interactive shell session", :aggregate_failures do
      dir = mktmpdir
      shell = dir/"myshell"
      File.write shell, <<~SH
        #!/bin/sh
        echo called > "#{dir}/called"
      SH
      FileUtils.chmod 0755, shell
      ENV["SHELL"] = shell.to_s

      expect { described_class.interactive }.not_to raise_error
      expect(dir/"called").to exist
    end

    def use_shell(script, name: "myshell")
      shell = mktmpdir/name
      shell.write("#!/bin/sh\n#{script}\n")
      shell.chmod 0755
      ENV["SHELL"] = shell.to_s
    end

    it "exports the formula being debugged to the shell", :aggregate_failures do
      use_shell "exit 0"
      f = formula("testball", url: "https://brew.sh/testball-1.0.tar.gz")

      described_class.interactive(f)

      expect(ENV.fetch("HOMEBREW_DEBUG_PREFIX")).to eq(f.prefix.to_s)
      expect(ENV.fetch("HOMEBREW_DEBUG_INSTALL")).to eq("testball")
    end

    it "creates a `.zshrc` for zsh when the home directory is temporary" do
      use_shell "exit 0", name: "zsh"
      home = mktmpdir/"home"
      ENV["HOME"] = home.to_s

      described_class.interactive

      expect(home/".zshrc").to exist
    end

    it "fails when the shell exits with a non-zero status" do
      use_shell "exit 3"

      expect { described_class.interactive }.to raise_error("Aborted due to non-zero exit status (3)")
    end

    it "fails when a signal terminates the shell" do
      use_shell "kill -KILL $$"

      expect { described_class.interactive }.to raise_error(/SIGKILL/)
    end
  end

  describe "::parent" do
    it "identifies the shell that started this process" do
      allow(Utils).to receive(:popen_read_text)
        .with("ps", "-p", Process.ppid.to_s, "-o", "ucomm=", err: :err)
        .and_return("zsh\n")

      expect(described_class.parent).to eq(:zsh)
    end
  end

  describe "::profile" do
    it "returns ~/.profile by default" do
      ENV["SHELL"] = "/bin/another_shell"
      expect(described_class.profile).to eq("~/.profile")
    end

    it "returns ~/.profile for sh" do
      ENV["SHELL"] = "/bin/sh"
      expect(described_class.profile).to eq("~/.profile")
    end

    it "returns ~/.profile for Bash" do
      ENV["SHELL"] = "/bin/bash"
      expect(described_class.profile).to eq("~/.profile")
    end

    it "returns /tmp/.zshrc for Zsh if ZDOTDIR is /tmp" do
      ENV["SHELL"] = "/bin/zsh"
      ENV["HOMEBREW_ZDOTDIR"] = "/tmp"
      expect(described_class.profile).to eq("/tmp/.zshrc")
    end

    it "returns ~/.zshrc for Zsh" do
      ENV["SHELL"] = "/bin/zsh"
      ENV["HOMEBREW_ZDOTDIR"] = nil
      expect(described_class.profile).to eq("~/.zshrc")
    end

    it "returns ~/.kshrc for Ksh" do
      ENV["SHELL"] = "/bin/ksh"
      expect(described_class.profile).to eq("~/.kshrc")
    end

    it "returns ~/.config/powershell/Microsoft.PowerShell_profile.ps1 for PowerShell" do
      ENV["SHELL"] = "/usr/bin/pwsh"
      expect(described_class.profile).to eq("~/.config/powershell/Microsoft.PowerShell_profile.ps1")
    end
  end

  describe "::from_path" do
    it "supports a raw command name" do
      expect(described_class.from_path("bash")).to eq(:bash)
    end

    it "supports full paths" do
      expect(described_class.from_path("/bin/bash")).to eq(:bash)
    end

    it "supports versions" do
      expect(described_class.from_path("zsh-5.2")).to eq(:zsh)
    end

    it "strips newlines" do
      expect(described_class.from_path("zsh-5.2\n")).to eq(:zsh)
    end

    it "returns nil when input is invalid" do
      expect([
        described_class.from_path(""),
        described_class.from_path("@@@@@@"),
        described_class.from_path("invalid_shell-4.2"),
      ]).to all(be_nil)
    end
  end

  test_each([
    ["", "''"],
    ["\\", "\\\\"],
    ["\n", "'\n'"],
    ["$", "\\$"],
    ["word", "word"],
  ]) do |input, expected|
    it "::sh_quote for #{input.inspect}" do
      expect(described_class.sh_quote(input)).to eq(expected)
    end
  end

  it "allows tilde expansion in sh values" do
    expect(described_class.sh_quote("~/tmp")).to eq("~/tmp")
  end

  test_each([
    ["", "''"],
    ["\\", "\\\\"],
    # NOTE: This test is different than for `sh`.
    ["\n", "'\\\n'"],
    ["$", "\\$"],
    ["word", "word"],
  ]) do |input, expected|
    it "::csh_quote for #{input.inspect}" do
      expect(described_class.csh_quote(input)).to eq(expected)
    end
  end

  it "allows tilde expansion in csh values" do
    expect(described_class.csh_quote("~/tmp")).to eq("~/tmp")
  end

  describe "::export_value" do
    it "supports PowerShell" do
      ENV["SHELL"] = "/usr/bin/pwsh"
      expect(described_class.export_value("HOMEBREW_FOO", "bar"))
        .to eq("$env:HOMEBREW_FOO = 'bar'")
    end

    it "quotes a PowerShell value that contains a single quote" do
      ENV["SHELL"] = "/usr/bin/pwsh"
      expect(described_class.export_value("HOMEBREW_FOO", "it's"))
        .to eq("$env:HOMEBREW_FOO = 'it''s'")
    end

    it "supports Bash" do
      ENV["SHELL"] = "/bin/bash"
      expect(described_class.export_value("HOMEBREW_FOO", "bar"))
        .to eq("export HOMEBREW_FOO=bar")
    end

    it "escapes a Bash value that needs quoting" do
      ENV["SHELL"] = "/bin/bash"
      expect(described_class.export_value("HOMEBREW_FOO", "/opt/home brew"))
        .to eq("export HOMEBREW_FOO=/opt/home\\ brew")
    end

    it "escapes a fish value that needs quoting" do
      ENV["SHELL"] = "/usr/local/bin/fish"
      expect(described_class.export_value("HOMEBREW_FOO", "/opt/home brew"))
        .to eq("set -gx HOMEBREW_FOO /opt/home\\ brew")
    end

    it "single-quotes an rc value" do
      ENV["SHELL"] = "/usr/bin/rc"
      expect(described_class.export_value("HOMEBREW_FOO", "it's a value"))
        .to eq("HOMEBREW_FOO=('it''s a value')")
    end

    it "supports tcsh" do
      ENV["SHELL"] = "/bin/tcsh"
      expect(described_class.export_value("HOMEBREW_FOO", "bar"))
        .to eq("setenv HOMEBREW_FOO bar;")
    end
  end

  describe "::profile_redirect_target" do
    it "escapes a zsh profile path that needs quoting" do
      ENV["SHELL"] = "/bin/zsh"
      ENV["HOMEBREW_ZDOTDIR"] = "/tmp/App Support"
      expect(described_class.set_variable_in_profile("HOMEBREW_FOO", "bar"))
        .to end_with(" >> /tmp/App\\ Support/.zshrc")
    end

    it "escapes a Bash profile path when prepending PATH" do
      ENV["SHELL"] = "/bin/bash"
      allow(described_class).to receive(:profile).and_return("/tmp/App Support/.bash_profile")
      expect(described_class.prepend_path_in_profile("/my/path"))
        .to end_with(" >> /tmp/App\\ Support/.bash_profile")
    end

    it "single-quotes an rc profile path that needs quoting" do
      ENV["SHELL"] = "/usr/bin/rc"
      allow(described_class).to receive(:profile).and_return("/tmp/App Support/.rcrc")
      expect(described_class.set_variable_in_profile("HOMEBREW_FOO", "bar"))
        .to end_with(" >> '/tmp/App Support/.rcrc'")
    end

    it "single-quotes a PowerShell profile path that needs quoting" do
      ENV["SHELL"] = "/usr/bin/pwsh"
      allow(described_class).to receive(:profile).and_return("/tmp/App Support/profile.ps1")
      expect(described_class.set_variable_in_profile("HOMEBREW_FOO", "bar"))
        .to end_with(" >> '/tmp/App Support/profile.ps1'")
    end

    it "quotes a profile path that contains a newline" do
      ENV["SHELL"] = "/bin/bash"
      allow(described_class).to receive(:profile).and_return("/tmp/a\nb/.bash_profile")
      expect(described_class.set_variable_in_profile("HOMEBREW_FOO", "bar"))
        .to end_with(" >> /tmp/a'\n'b/.bash_profile")
    end

    it "quotes newlines in a tcsh profile path" do
      ENV["SHELL"] = "/bin/tcsh"
      allow(described_class).to receive(:profile).and_return("/tmp/a\nb/.tcshrc")
      expect(described_class.set_variable_in_profile("HOMEBREW_FOO", "bar"))
        .to end_with(" >> /tmp/a'\\\n'b/.tcshrc")
    end
  end

  describe "command execution" do
    let(:profile) { mktmpdir/"App Support/profile" }

    before do
      ENV["SHELL"] = "/bin/bash"
      profile.dirname.mkpath
      profile.write ""
      allow(described_class).to receive(:profile).and_return(profile.to_s)
    end

    it "preserves an exported Bash value" do
      command = described_class.export_value("HOMEBREW_FOO", "it's a value", :bash)
      expect(Utils.popen_read_text("bash", "-c", "#{command}; printf '%s' \"$HOMEBREW_FOO\""))
        .to eq("it's a value")
    end

    it "writes a variable into a profile whose path contains spaces" do
      command = described_class.set_variable_in_profile("HOMEBREW_FOO", "it's a value")
      Utils.popen_read_text("bash", "-c", command, err: :out)

      expect(Utils.popen_read_text("bash", "-c", ". #{profile.to_s.shellescape}; printf '%s' \"$HOMEBREW_FOO\""))
        .to eq("it's a value")
    end

    it "prepends a path through a profile whose path contains spaces" do
      command = described_class.prepend_path_in_profile("/opt/home brew/bin")
      Utils.popen_read_text("bash", "-c", command, err: :out)

      expect(Utils.popen_read_text("bash", "-c",
                                   "PATH=/usr/bin:/bin; . #{profile.to_s.shellescape}; printf '%s' \"$PATH\""))
        .to eq("/opt/home brew/bin:/usr/bin:/bin")
    end
  end

  describe "::prepend_path_in_profile" do
    let(:path) { "/my/path" }

    it "supports tcsh" do
      ENV["SHELL"] = "/bin/tcsh"
      expect(described_class.prepend_path_in_profile(path))
        .to eq("printf '%s\\n' setenv\\ PATH\\ #{path}:\\$PATH >> #{described_class.profile}")
    end

    it "supports Bash" do
      ENV["SHELL"] = "/bin/bash"
      expect(described_class.prepend_path_in_profile(path))
        .to eq("printf '%s\\n' export\\ PATH\\=#{path}:\\$PATH >> #{described_class.profile}")
    end

    it "escapes a Bash path that needs quoting" do
      ENV["SHELL"] = "/bin/bash"
      expect(described_class.prepend_path_in_profile("/opt/home brew/bin"))
        .to eq("printf '%s\\n' export\\ PATH\\=/opt/home\\\\\\ brew/bin:\\$PATH >> #{described_class.profile}")
    end

    it "keeps the command runnable when the path contains a single quote" do
      ENV["SHELL"] = "/bin/bash"
      expect(described_class.prepend_path_in_profile("/Users/o'brien/bin"))
        .to eq("printf '%s\\n' export\\ PATH\\=/Users/o\\\\\\'brien/bin:\\$PATH >> #{described_class.profile}")
    end

    it "supports fish" do
      ENV["SHELL"] = "/usr/local/bin/fish"
      ENV["fish_user_paths"] = "/some/path"
      expect(described_class.prepend_path_in_profile(path))
        .to eq("fish_add_path #{path}")
    end

    it "supports PowerShell" do
      ENV["SHELL"] = "/usr/bin/pwsh"
      expect(described_class.prepend_path_in_profile(path))
        .to eq("'$env:PATH = ''#{path}'' + \":$env:PATH\"' >> #{described_class.profile}")
    end

    it "single-quotes an rc path" do
      ENV["SHELL"] = "/usr/bin/rc"
      expect(described_class.prepend_path_in_profile("/opt/home brew/bin"))
        .to eq("echo 'path=(''/opt/home brew/bin'' $path)' >> #{described_class.profile}")
    end
  end

  describe "::set_variable_in_profile" do
    it "supports mksh" do
      ENV["SHELL"] = "/bin/mksh"
      expect(described_class.set_variable_in_profile("HOMEBREW_FOO", "bar"))
        .to eq("printf '%s\\n' export\\ HOMEBREW_FOO\\=bar >> #{described_class.profile}")
    end

    it "supports PowerShell" do
      ENV["SHELL"] = "/usr/bin/pwsh"
      expect(described_class.set_variable_in_profile("HOMEBREW_FOO", "bar"))
        .to eq("'$env:HOMEBREW_FOO = ''bar''' >> #{described_class.profile}")
    end

    it "single-quotes an rc value" do
      ENV["SHELL"] = "/usr/bin/rc"
      expect(described_class.set_variable_in_profile("HOMEBREW_FOO", "a b"))
        .to eq("echo 'HOMEBREW_FOO=(''a b'')' >> #{described_class.profile}")
    end

    it "keeps the command runnable when the value contains a single quote" do
      ENV["SHELL"] = "/bin/bash"
      expect(described_class.set_variable_in_profile("HOMEBREW_FOO", "it's"))
        .to eq("printf '%s\\n' export\\ HOMEBREW_FOO\\=it\\\\\\'s >> #{described_class.profile}")
    end

    it "keeps the fish command runnable when the value contains a single quote" do
      ENV["SHELL"] = "/usr/local/bin/fish"
      expect(described_class.set_variable_in_profile("HOMEBREW_FOO", "it's"))
        .to eq("printf '%s\\n' set\\ -gx\\ HOMEBREW_FOO\\ it\\\\\\'s >> #{described_class.profile}")
    end
  end

  test_each([
    ["", "''"],
    ["word", "'word'"],
    # A literal single quote is doubled; nothing else is special.
    ["it's", "'it''s'"],
    ["$env:PATH", "'$env:PATH'"],
  ]) do |input, expected|
    it "::pwsh_quote for #{input.inspect}" do
      expect(described_class.pwsh_quote(input)).to eq(expected)
    end
  end

  describe "::shell_with_prompt" do
    let(:home) { HOMEBREW_TEMP.to_s }
    let(:notice) { "" }
    let(:prompt) { "test" }
    let(:path) { "/some/path" }

    it "returns zsh-specific prompt configuration" do
      preferred_path = "/bin/zsh"
      ENV["SHELL"] = preferred_path
      ENV["PATH"] = path
      zdotdir = "#{HOMEBREW_TEMP}/brew-zsh-prompt-#{Process.euid}"
      expect(described_class.shell_with_prompt(prompt, preferred_path:, notice:, home:)).to eq \
        "BREW_PROMPT_PATH=\"#{path}\" BREW_PROMPT_TYPE=\"#{prompt}\" ZDOTDIR=\"#{zdotdir}\" #{preferred_path}"
    end

    it "returns bash-specific prompt configuration" do
      preferred_path = "/bin/bash"
      ENV["SHELL"] = "/bin/bash"
      ENV["PATH"] = path
      rcfile = "#{HOMEBREW_LIBRARY_PATH}/utils/bash/brew-sh-prompt-bashrc.bash"
      expect(described_class.shell_with_prompt(prompt, preferred_path:, notice:, home:)).to eq \
        "BREW_PROMPT_PATH=\"#{path}\" BREW_PROMPT_TYPE=\"#{prompt}\" #{preferred_path} --rcfile \"#{rcfile}\""
    end

    it "returns generic shell prompt configuration" do
      preferred_path = "/bin/dash"
      ENV["SHELL"] = preferred_path
      expect(described_class.shell_with_prompt(prompt, preferred_path:, notice:, home:)).to eq \
        "PS1=\"\\[\\033[1;32m\\]#{prompt} \\[\\033[1;31m\\]\\w \\[\\033[1;34m\\]$\\[\\033[0m\\] \" #{preferred_path}"
    end

    it "outputs the notice and how to hide it" do
      expect { described_class.shell_with_prompt("test", preferred_path: "/bin/bash", notice: "Test Notice") }
        .to output(<<~EOS).to_stdout
          Test Notice
          Hide these hints with `HOMEBREW_NO_ENV_HINTS=1` (see `man brew`).
          Type `exit` to leave.
        EOS
    end

    it "hides the notice when hints are disabled" do
      ENV["HOMEBREW_NO_ENV_HINTS"] = "1"
      expect { described_class.shell_with_prompt("test", preferred_path: "/bin/bash", notice: "Test Notice") }
        .not_to output.to_stdout
    end
  end
end
