# typed: strict
# frozen_string_literal: true

module Utils
  module Git
    sig { params(author: T::Boolean, committer: T::Boolean).void }
    def self.set_name_email!(author: true, committer: true)
      if Homebrew::EnvConfig.git_name
        ENV["GIT_AUTHOR_NAME"] = Homebrew::EnvConfig.git_name if author
        ENV["GIT_COMMITTER_NAME"] = Homebrew::EnvConfig.git_name if committer
      end

      if Homebrew::EnvConfig.git_committer_name && committer
        ENV["GIT_COMMITTER_NAME"] = Homebrew::EnvConfig.git_committer_name
      end

      if Homebrew::EnvConfig.git_email
        ENV["GIT_AUTHOR_EMAIL"] = Homebrew::EnvConfig.git_email if author
        ENV["GIT_COMMITTER_EMAIL"] = Homebrew::EnvConfig.git_email if committer
      end

      return unless committer
      return unless Homebrew::EnvConfig.git_committer_email

      ENV["GIT_COMMITTER_EMAIL"] = Homebrew::EnvConfig.git_committer_email
    end

    sig { void }
    def self.setup_gpg!
      gnupg_bin = Utils::Path.formula_opt_bin("gnupg")
      return unless gnupg_bin.directory?

      ENV["PATH"] = PATH.new(ENV.fetch("PATH")).prepend(gnupg_bin).to_s
    end
  end
end
