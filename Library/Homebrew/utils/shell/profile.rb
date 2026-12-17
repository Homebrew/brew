# typed: strict
# frozen_string_literal: true

module Utils
  module Shell
    module_function

    # Quote values. Quoting keys is overkill.
    sig { params(key: String, value: String, shell: T.nilable(Symbol)).returns(T.nilable(String)) }
    def export_value(key, value, shell = preferred)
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
    def profile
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
    def profile_redirect_target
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
    def set_variable_in_profile(variable, value)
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
    def prepend_path_in_profile(path)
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
    def csh_quote(str)
      # Newlines have to be specially quoted in `csh`.
      sh_quote(str).gsub("'\n'", "'\\\n'")
    end

    # PowerShell and rc single-quoted strings escape `'` as `''`.
    sig { params(str: String).returns(String) }
    def pwsh_quote(str)
      "'#{str.gsub("'", "''")}'"
    end

    sig { params(str: String).returns(String) }
    def sh_quote(str)
      # Allow tilde expansion in paths such as ~/tmp.
      Shellwords.escape(str).gsub("\\~", "~")
    end
  end
end
