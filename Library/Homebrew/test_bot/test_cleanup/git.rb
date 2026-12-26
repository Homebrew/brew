# typed: strict
# frozen_string_literal: true

module Homebrew
  module TestBot
    class TestCleanup
      protected

      sig { params(repository: String).void }
      def reset_if_needed(repository)
        default_ref = default_origin_ref(repository)

        return if system(git.to_s, "-C", repository, "diff", "--quiet", default_ref)

        test git.to_s, "-C", repository, "reset", "--hard", default_ref
      end

      private

      sig { params(repository: String).returns(String) }
      def default_origin_ref(repository)
        default_branch = Utils.popen_read(
          git, "-C", repository, "symbolic-ref", "refs/remotes/origin/HEAD", "--short"
        ).strip.presence
        default_branch ||= "origin/main"
        default_branch
      end

      sig { params(repository: String).void }
      def checkout_branch_if_needed(repository)
        # We limit this to two parts, because branch names can have slashes in
        default_branch = default_origin_ref(repository).split("/", 2).last
        current_branch = Utils.safe_popen_read(
          git, "-C", repository, "symbolic-ref", "HEAD", "--short"
        ).strip
        return if default_branch == current_branch

        test git.to_s, "-C", repository, "checkout", "-f", default_branch.to_s
      end

      sig { params(repository: String).void }
      def cleanup_git_meta(repository)
        pr_locks = "#{repository}/.git/refs/remotes/*/pr/*/*.lock"
        Dir.glob(pr_locks) { |lock| FileUtils.rm_f lock }
        FileUtils.rm_f "#{repository}/.git/gc.log"
      end

      sig { params(repository: String).void }
      def clean_if_needed(repository)
        clean_args = [
          "-dx",
          "--exclude=/*.bottle*.*",
          "--exclude=/Library/Taps",
          "--exclude=/Library/Homebrew/vendor",
        ]
        return if Utils.safe_popen_read(
          git, "-C", repository, "clean", "--dry-run", *clean_args
        ).strip.empty?

        test git.to_s, "-C", repository, "clean", "-ff", *clean_args
      end

      sig { params(repository: String).void }
      def prune_if_needed(repository)
        return unless Utils.safe_popen_read(
          "#{git} -C '#{repository}' -c gc.autoDetach=false gc --auto 2>&1",
        ).include?("git prune")

        test git.to_s, "-C", repository, "prune"
      end
    end
  end
end
