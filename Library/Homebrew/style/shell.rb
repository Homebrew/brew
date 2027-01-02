# typed: strict
# frozen_string_literal: true

module Homebrew
  module Style
    sig {
      params(
        files:           T::Array[Pathname],
        output_type:     Symbol,
        fix:             T::Boolean,
        shellcheck_path: T.nilable(Pathname),
        out:             T.any(IO, StringIO),
        err:             T.any(IO, StringIO),
      ).returns(T.nilable(T.any(T::Boolean, T::Array[T::Hash[String, T.untyped]])))
    }
    def self.run_shellcheck(files, output_type, fix: false, shellcheck_path: nil, out: $stdout, err: $stderr)
      shellcheck_path ||= shellcheck
      files = shell_scripts if files.blank?

      files = files.map(&:realpath) # use absolute file paths

      args = [
        "--shell=bash",
        "--enable=all",
        "--external-sources",
        "--source-path=#{HOMEBREW_LIBRARY}",
      ]

      if fix
        # patch options:
        #   -g 0 (--get=0)       : suppress environment variable `PATCH_GET`
        #   -f   (--force)       : we know what we are doing, force apply patches
        #   -d / (--directory=/) : change to root directory, since we use absolute file paths
        #   -p0  (--strip=0)     : do not strip path prefixes, since we are at root directory
        # NOTE: We use short flags for compatibility.
        patch_command = %w[patch -g 0 -f -d / -p0]
        patches = shellcheck_chunks(shellcheck_path, files, ["--format=diff", *args]).map(&:stdout).join
        Utils.safe_popen_write(*patch_command) { |p| p.write(patches) } if patches.present?
      end

      case output_type
      when :print
        print_args = ["--format=tty", *args]
        print_args << "--color=always" if Tty.color?
        results = shellcheck_chunks(shellcheck_path, files, print_args)
        results.each do |result|
          out.print result.stdout
          err.print result.stderr
        end
        results.all?(&:success?)
      when :json
        results = shellcheck_chunks(shellcheck_path, files, ["--format=json", *args])
        json = results.flat_map { |result| json_result!(result) }

        # Convert to same format as RuboCop offenses.
        severity_hash = { "style" => "refactor", "info" => "convention" }
        json.group_by { |v| v["file"] }
            .map do |k, v|
          {
            "path"     => k,
            "offenses" => v.map do |o|
              o.delete("file")

              o["cop_name"] = "SC#{o.delete("code")}"

              level = o.delete("level")
              o["severity"] = severity_hash.fetch(level, level)

              line = o.delete("line")
              column = o.delete("column")

              o["corrected"] = false
              o["correctable"] = o.delete("fix").present?

              o["location"] = {
                "start_line"   => line,
                "start_column" => column,
                "last_line"    => o.delete("endLine"),
                "last_column"  => o.delete("endColumn"),
                "line"         => line,
                "column"       => column,
              }

              o
            end,
          }
        end
      end
    end

    sig {
      params(
        shellcheck_path: Pathname,
        files:           T::Array[Pathname],
        args:            T::Array[String],
      ).returns(T::Array[SystemCommand::Result])
    }
    private_class_method def self.shellcheck_chunks(shellcheck_path, files, args)
      require "hardware"

      chunk_count = [Hardware::CPU.cores, files.length].min
      return [] if chunk_count.zero?

      files.each_slice((files.length.to_f / chunk_count).ceil).map do |chunk|
        Thread.new do
          run_linter(shellcheck_path, [*args, "--"], chunk, timeout: SHELLCHECK_TIMEOUT)
        end
      end.map(&:value)
    end

    sig {
      params(
        files:      T::Array[Pathname],
        fix:        T::Boolean,
        shfmt_path: T.nilable(Pathname),
        out:        T.any(IO, StringIO),
        err:        T.any(IO, StringIO),
      ).returns(T::Boolean)
    }
    def self.run_shfmt!(files, fix: false, shfmt_path: nil, out: $stdout, err: $stderr)
      files = shell_scripts if files.blank?
      # Do not format completions and Dockerfile
      files -= [HOMEBREW_REPOSITORY/"completions/bash/brew", HOMEBREW_REPOSITORY/"Dockerfile"]
      return true if files.empty?

      result = run_linter(shfmt_path || shfmt,
                          [fix ? "--write" : "--diff", "--language-dialect", "bash", "--indent", "2",
                           "--case-indent", "--block-next-line", "--"], files, timeout: SHFMT_TIMEOUT)
      out.print result.stdout
      err.print result.stderr
      result.success?
    end

    sig { returns(T::Array[Pathname]) }
    def self.shell_scripts
      [
        HOMEBREW_BREW_FILE.realpath,
        HOMEBREW_REPOSITORY/"completions/bash/brew",
        HOMEBREW_REPOSITORY/"Dockerfile",
        *HOMEBREW_REPOSITORY.glob(".devcontainer/**/*.sh"),
        *HOMEBREW_REPOSITORY.glob(".github/scripts/*.sh"),
        *HOMEBREW_REPOSITORY.glob("docs/mdm/*.sh"),
        *HOMEBREW_REPOSITORY.glob("package/scripts/*"),
        *HOMEBREW_LIBRARY.glob("Homebrew/**/*.sh").reject { |path| path.to_s.include?("/vendor/") },
        *HOMEBREW_LIBRARY.glob("Homebrew/shims/**/*")
                         .map(&:realpath)
                         .uniq
                         .reject(&:directory?)
                         .reject { |path| path.basename.to_s == "cc" }
                         .select do |path|
                           %r{^#! ?/bin/(?:ba)?sh( |$)}.match?(path.read(13))
                         end,
        *HOMEBREW_LIBRARY.glob("Homebrew/{dev-,}cmd/*.sh"),
        *HOMEBREW_LIBRARY.glob("Homebrew/{cask/,}utils/*.sh"),
      ]
    end

    sig { returns(Pathname) }
    def self.shellcheck
      require "formula"
      executable = Formula["shellcheck"].ensure_installed!(latest:     true,
                                                           reason:     "shell style checks",
                                                           executable: "shellcheck")
      T.cast(executable, Pathname)
    end

    sig { returns(Pathname) }
    def self.shfmt
      require "formula"
      executable = Formula["shfmt"].ensure_installed!(latest:     true,
                                                      reason:     "formatting shell scripts",
                                                      executable: "shfmt")
      T.cast(executable, Pathname)
    end
  end
end
