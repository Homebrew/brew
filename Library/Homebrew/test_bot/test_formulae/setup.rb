# typed: strict
# frozen_string_literal: true

module Homebrew
  module TestBot
    class TestFormulae
      # A build could poison the package manager caches for the builds after
      # it, so start each one with only the caches that verify their contents.
      sig { void }
      def cleanup_package_manager_caches
        return if ENV["HOMEBREW_GITHUB_ACTIONS"].blank?

        paths = Homebrew::PackageManagerCache.paths.select(&:exist?).reject do |path|
          Homebrew::PackageManagerCache::CONTENT_ADDRESSED_DIRECTORIES.include?(path.basename.to_s)
        end
        # Go makes its module cache read-only.
        paths.each { |path| FileUtils.chmod_R("u+w", path, force: true) }
        FileUtils.rm_rf paths
      end

      protected

      sig { params(formula: Formula).returns(T::Boolean) }
      def downloads_using_homebrew_curl?(formula)
        [formula.stable, formula.head].compact.any? do |spec|
          spec.using == :homebrew_curl || spec.resources.values.any? { |r| r.using == :homebrew_curl }
        end
      end

      sig { params(formula: Formula).void }
      def install_curl_if_needed(formula)
        return unless downloads_using_homebrew_curl?(formula)

        test "brew", "install", "curl",
             env: { "HOMEBREW_DEVELOPER" => nil }
      end

      sig { params(deps: T::Array[Dependency], reqs: T::Array[Requirement]).void }
      def install_mercurial_if_needed(deps, reqs)
        return if (deps | reqs).none? { |d| d.name == "mercurial" && d.build? }

        test "brew", "install", "mercurial",
             env: { "HOMEBREW_DEVELOPER" => nil }
      end

      sig { params(deps: T::Array[Dependency], reqs: T::Array[Requirement]).void }
      def install_subversion_if_needed(deps, reqs)
        return if (deps | reqs).none? { |d| d.name == "subversion" && d.build? }

        test "brew", "install", "subversion",
             env: { "HOMEBREW_DEVELOPER" => nil }
      end

      sig { params(keep_formulae: T::Array[String], args: Homebrew::Cmd::TestBotCmd::Args).void }
      def cleanup_during!(keep_formulae = [], args:)
        return unless cleanup?(args)
        return unless HOMEBREW_CACHE.exist?

        free_gb = Utils.safe_popen_read({ "BLOCKSIZE" => (1000 ** 3).to_s }, "df", HOMEBREW_CACHE.to_s)
                       .lines
                       .fetch(1) # HOMEBREW_CACHE
                       .split[3] # free GB
                       .to_i
        return if free_gb > 10

        test_header(:TestFormulae, method: :cleanup_during!)

        # HOMEBREW_LOGS can be a subdirectory of HOMEBREW_CACHE.
        # Preserve the logs in that case.
        logs_are_in_cache = HOMEBREW_LOGS.ascend.include?(HOMEBREW_CACHE)
        should_save_logs = logs_are_in_cache && HOMEBREW_LOGS.exist?

        test "mv", HOMEBREW_LOGS.to_s, (tmpdir = Dir.mktmpdir) if should_save_logs
        FileUtils.chmod_R "u+rw", HOMEBREW_CACHE, force: true
        test "rm", "-rf", HOMEBREW_CACHE.to_s
        if should_save_logs
          FileUtils.mkdir_p HOMEBREW_LOGS.parent
          test "mv", "#{tmpdir}/#{HOMEBREW_LOGS.basename}", HOMEBREW_LOGS.to_s
        end

        if @cleaned_up_during.blank?
          @cleaned_up_during = T.let(true, T.nilable(T::Boolean))
          return
        end

        installed_formulae = Utils.safe_popen_read("brew", "list", "--full-name", "--formulae").split("\n")
        uninstallable_formulae = installed_formulae - keep_formulae

        @installed_formulae_deps ||= Hash.new do |h, formula|
          h[formula] = Utils.safe_popen_read("brew", "deps", "--full-name", formula).split("\n")
        end

        uninstallable_formulae.reject! do |name|
          keep_formulae.any? { |f| @installed_formulae_deps[f].include?(name) }
        end

        return if uninstallable_formulae.blank?

        test "brew", "uninstall", "--force", "--ignore-dependencies", *uninstallable_formulae
      end
    end
  end
end
