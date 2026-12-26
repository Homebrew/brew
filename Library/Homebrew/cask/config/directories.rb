# typed: strict
# frozen_string_literal: true

module Cask
  class Config
    sig { returns(ConfigHash) }
    def env
      @env ||= self.class.canonicalize(
        Homebrew::EnvConfig.cask_opts
          .select { |arg| arg.include?("=") }
          .map { |arg| T.cast(arg.split("=", 2), [String, String]) }
          .to_h do |(flag, value)|
            # command-line flags are hyphenated (e.g. --input-methoddir) but config keys use underscores
            key = flag.sub(/^--/, "").tr("-", "_")
            # converts --language flag to :languages config key
            if key == "language"
              key = "languages"
              value = value.split(",")
            end

            [key.to_sym, value]
          end,
      )
    end

    sig { returns(Pathname) }
    def binarydir
      @binarydir ||= HOMEBREW_PREFIX/"bin"
    end

    sig { returns(Pathname) }
    def manpagedir
      @manpagedir ||= HOMEBREW_PREFIX/"share/man"
    end

    sig { returns(Pathname) }
    def bash_completion
      @bash_completion ||= HOMEBREW_PREFIX/"etc/bash_completion.d"
    end

    sig { returns(Pathname) }
    def zsh_completion
      @zsh_completion ||= HOMEBREW_PREFIX/"share/zsh/site-functions"
    end

    sig { returns(Pathname) }
    def fish_completion
      @fish_completion ||= HOMEBREW_PREFIX/"share/fish/vendor_completions.d"
    end

    sig { returns(Pathname) }
    def pwsh_completion
      @pwsh_completion ||= HOMEBREW_PREFIX/"share/pwsh/completions"
    end

    sig { returns(T::Array[String]) }
    def languages
      [
        *explicit.fetch(:languages, []),
        *env.fetch(:languages, []),
        *default.fetch(:languages, []),
      ].uniq.select do |lang|
        # Ensure all languages are valid.
        Locale.parse(lang)
        true
      rescue Locale::ParserError
        false
      end
    end

    sig { params(languages: T::Array[String]).void }
    def languages=(languages)
      explicit[:languages] = languages
    end

    DEFAULT_DIRS.each_key do |dir|
      define_method(dir) do
        T.bind(self, Config)
        explicit.fetch(dir, env.fetch(dir, default.fetch(dir)))
      end

      define_method(:"#{dir}=") do |path|
        T.bind(self, Config)
        explicit[dir] = Pathname(path).expand_path
      end
    end
  end
end
