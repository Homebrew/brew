# typed: strict
# frozen_string_literal: true

require "shellwords"

require "utils/path"
require "utils/popen"

module Utils
  module Shell
    extend T::Helpers

    requires_ancestor { Kernel }

    sig { params(cmd: String, path: PATH::Elements).returns(T.nilable(Pathname)) }
    module_function def which(cmd, path = ENV.fetch("PATH"))
      PATH.new(path).each do |entry|
        begin
          executable = File.expand_path(cmd, entry)
        rescue ArgumentError
          next
        end
        return Pathname.new(executable) if File.file?(executable) && File.executable?(executable)
      end
      nil
    end

    sig {
      type_parameters(:U)
        .params(
          hash:   T::Hash[Object, T.nilable(T.any(PATH, Pathname, String))],
          _block: T.proc.returns(T.type_parameter(:U)),
        ).returns(T.type_parameter(:U))
    }
    module_function def with_env(hash, &_block)
      old_values = {}
      begin
        hash.each do |key, value|
          key = key.to_s
          old_values[key] = ENV.delete(key)
          ENV[key] = value&.to_s
        end

        yield
      ensure
        ENV.update(old_values)
      end
    end

    sig { type_parameters(:U).params(block: T.proc.returns(T.type_parameter(:U))).returns(T.type_parameter(:U)) }
    module_function def with_homebrew_path(&block)
      with_env(PATH: PATH.new(ORIGINAL_PATHS).to_s, &block)
    end

    sig { params(formula: T.nilable(Formula)).void }
    module_function def interactive(formula = nil)
      unless formula.nil?
        ENV["HOMEBREW_DEBUG_PREFIX"] = formula.prefix.to_s
        ENV["HOMEBREW_DEBUG_INSTALL"] = formula.full_name
      end

      if preferred == :zsh && (home = Dir.home).start_with?(Utils::Path.resolved_path(HOMEBREW_TEMP).to_s)
        FileUtils.mkdir_p home
        FileUtils.touch "#{home}/.zshrc"
      end

      Process.wait Process.spawn(
        { "TERM" => ENV.fetch("HOMEBREW_TERM", ENV.fetch("TERM", nil)) }, preferred_path(default: "/bin/bash")
      )

      return if $CHILD_STATUS.success?
      raise "Aborted due to non-zero exit status (#{$CHILD_STATUS.exitstatus})" if $CHILD_STATUS.exited?

      raise $CHILD_STATUS.inspect
    end

    # Take a path and heuristically convert it to a shell name,
    # return `nil` if there's no match.
    sig { params(path: String).returns(T.nilable(Symbol)) }
    module_function def from_path(path)
      # handle possible version suffix like `zsh-5.2`
      shell = File.basename(path).sub(/-.*\z/m, "").to_sym
      shell if SHELL_PROFILE_MAP.key?(shell)
    end

    sig { params(default: String).returns(String) }
    module_function def preferred_path(default: "")
      ENV.fetch("SHELL", default)
    end

    sig { returns(T.nilable(Symbol)) }
    module_function def preferred
      from_path(preferred_path)
    end

    sig { returns(T.nilable(Symbol)) }
    module_function def parent
      from_path(Utils.popen_read_text("ps", "-p", Process.ppid.to_s, "-o", "ucomm=", err: :err).strip)
    end

    sig { params(type: String, preferred_path: String, notice: T.nilable(String), home: String).returns(String) }
    module_function def shell_with_prompt(type, preferred_path:, notice:, home: Dir.home)
      path = ENV.fetch("PATH")
      subshell = case from_path(preferred_path)
      when :zsh
        zdotdir = Pathname.new(HOMEBREW_TEMP/"brew-zsh-prompt-#{Process.euid}")
        zdotdir.mkpath
        FileUtils.chmod_R(0700, zdotdir)
        FileUtils.cp(HOMEBREW_LIBRARY_PATH/"utils/zsh/brew-sh-prompt-zshrc.zsh", zdotdir/".zshrc")
        %w[.zshenv .zcompdump .zsh_history .zsh_sessions].each do |file|
          FileUtils.ln_sf("#{home}/#{file}", zdotdir/file)
        end
        <<~ZSH.strip
          BREW_PROMPT_PATH="#{path}" BREW_PROMPT_TYPE="#{type}" ZDOTDIR="#{zdotdir}" #{preferred_path}
        ZSH
      when :bash
        <<~BASH.strip
          BREW_PROMPT_PATH="#{path}" BREW_PROMPT_TYPE="#{type}" #{preferred_path} --rcfile "#{HOMEBREW_LIBRARY_PATH}/utils/bash/brew-sh-prompt-bashrc.bash"
        BASH
      else
        "PS1=\"\\[\\033[1;32m\\]#{type} \\[\\033[1;31m\\]\\w \\[\\033[1;34m\\]$\\[\\033[0m\\] \" #{preferred_path}"
      end

      if notice.present? && !Homebrew::EnvConfig.no_env_hints?
        puts notice, <<~EOS
          Hide these hints with `HOMEBREW_NO_ENV_HINTS=1` (see `man brew`).
          Type `exit` to leave.
        EOS
      end
      $stdout.flush

      subshell
    end

    # Quote values. Quoting keys is overkill.
    sig { params(key: String, value: String, shell: T.nilable(Symbol)).returns(T.nilable(String)) }
    module_function def export_value(key, value, shell = preferred)
      case shell
      when :bash, :ksh, :mksh, :sh, :zsh
        "export #{key}=#{sh_quote(value)}"
      when :fish
        # fish quoting is mostly Bourne compatible except that
        # a single quote can be included in a single-quoted string via \'
        # and a literal \ can be included via \\
        "set -gx #{key} #{sh_quote(value)}"
      when :pwsh
        "$env:#{key} = #{pwsh_quote(value)}"
      when :rc
        "#{key}=(#{pwsh_quote(value)})"
      when :csh, :tcsh
        "setenv #{key} #{csh_quote(value)};"
      end
    end

    # Return the shell profile file based on user's preferred shell.
    sig { returns(String) }
    module_function def profile
      case preferred
      when :bash
        bash_profile = "#{Dir.home}/.bash_profile"
        return bash_profile if File.exist? bash_profile
      when :pwsh
        pwsh_profile = "#{Dir.home}/.config/powershell/Microsoft.PowerShell_profile.ps1"
        return pwsh_profile if File.exist? pwsh_profile
      when :rc
        rc_profile = "#{Dir.home}/.rcrc"
        return rc_profile if File.exist? rc_profile
      when :zsh
        return "#{ENV["HOMEBREW_ZDOTDIR"]}/.zshrc" if ENV["HOMEBREW_ZDOTDIR"].present?
      end

      SHELL_PROFILE_MAP.fetch(preferred || :sh, "~/.profile")
    end

    # Return {profile} quoted for redirection in the user's shell.
    sig { returns(String) }
    module_function def profile_redirect_target
      target = profile
      case preferred
      when :rc, :pwsh
        target.start_with?("~/") ? target : pwsh_quote(target)
      when :csh, :tcsh
        csh_quote(target)
      else
        sh_quote(target)
      end
    end

    sig { params(variable: String, value: String).returns(T.nilable(String)) }
    module_function def set_variable_in_profile(variable, value)
      case preferred
      when :bash, :ksh, :mksh, :sh, :zsh, nil
        "printf '%s\\n' #{sh_quote("export #{variable}=#{sh_quote(value)}")} >> #{profile_redirect_target}"
      when :pwsh
        "#{pwsh_quote("$env:#{variable} = #{pwsh_quote(value)}")} >> #{profile_redirect_target}"
      when :rc
        "echo #{pwsh_quote("#{variable}=(#{pwsh_quote(value)})")} >> #{profile_redirect_target}"
      when :csh, :tcsh
        "printf '%s\\n' #{csh_quote("setenv #{variable} #{csh_quote(value)}")} >> #{profile_redirect_target}"
      when :fish
        "printf '%s\\n' #{sh_quote("set -gx #{variable} #{sh_quote(value)}")} >> #{profile_redirect_target}"
      end
    end

    sig { params(path: String).returns(T.nilable(String)) }
    module_function def prepend_path_in_profile(path)
      case preferred
      when :bash, :ksh, :mksh, :sh, :zsh, nil
        "printf '%s\\n' #{sh_quote("export PATH=#{sh_quote(path)}:$PATH")} >> #{profile_redirect_target}"
      when :pwsh
        "#{pwsh_quote("$env:PATH = #{pwsh_quote(path)} + \":$env:PATH\"")} >> #{profile_redirect_target}"
      when :rc
        "echo #{pwsh_quote("path=(#{pwsh_quote(path)} $path)")} >> #{profile_redirect_target}"
      when :csh, :tcsh
        "printf '%s\\n' #{csh_quote("setenv PATH #{csh_quote(path)}:$PATH")} >> #{profile_redirect_target}"
      when :fish
        "fish_add_path #{sh_quote(path)}"
      end
    end

    SHELL_PROFILE_MAP = T.let(
      {
        bash: "~/.profile",
        csh:  "~/.cshrc",
        fish: "~/.config/fish/config.fish",
        ksh:  "~/.kshrc",
        mksh: "~/.kshrc",
        pwsh: "~/.config/powershell/Microsoft.PowerShell_profile.ps1",
        rc:   "~/.rcrc",
        sh:   "~/.profile",
        tcsh: "~/.tcshrc",
        zsh:  "~/.zshrc",
      }.freeze,
      T::Hash[Symbol, String],
    )

    sig { params(str: String).returns(String) }
    module_function def csh_quote(str)
      # Newlines have to be specially quoted in `csh`.
      sh_quote(str).gsub("'\n'", "'\\\n'")
    end

    # PowerShell and rc single-quoted strings escape `'` as `''`.
    sig { params(str: String).returns(String) }
    module_function def pwsh_quote(str)
      "'#{str.gsub("'", "''")}'"
    end

    sig { params(str: String).returns(String) }
    module_function def sh_quote(str)
      # Allow tilde expansion in paths such as ~/tmp.
      Shellwords.escape(str).gsub("\\~", "~")
    end
  end
end
