# typed: strict
# frozen_string_literal: true

module Homebrew
  module TestBot
    module_function

    HOMEBREW_TAP_REGEX = %r{^([\w-]+)/homebrew-([\w-]+)$}

    sig { params(tap: T.nilable(Tap)).void }
    def trust_test_tap!(tap)
      return if tap.nil? || tap.official?

      action = Homebrew::Trust.trust!(:tap, tap) ? "Trusted" : "Already trusted"
      Homebrew::TestBot.ohai "#{action} tap: #{tap.name}"
    end

    sig { params(tap: T.nilable(String)).returns(T.nilable(Tap)) }
    def resolve_test_tap(tap = nil)
      return Tap.fetch(tap) if tap

      # Get tap from GitHub Actions GITHUB_REPOSITORY
      git_url = ENV.fetch("GITHUB_REPOSITORY", nil)
      return Tap.from_path(Dir.pwd) if git_url.blank?

      url_path = git_url.sub(%r{^https?://github\.com/}, "")
                        .chomp("/")
                        .sub(/\.git$/, "")

      return CoreTap.instance if url_path == CoreTap.instance.full_name

      begin
        Tap.fetch(url_path) if url_path.match?(HOMEBREW_TAP_REGEX)
      rescue
        # Don't care if tap fetch fails
        nil
      end
    end
  end
end
