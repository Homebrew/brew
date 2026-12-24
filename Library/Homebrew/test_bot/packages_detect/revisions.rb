# typed: strict
# frozen_string_literal: true

module Homebrew
  module TestBot
    class PackagesDetect
      sig { returns([T.nilable(String), String, String, String]) }
      def revision_range
        url = nil
        origin_ref = "origin/HEAD"

        github_repository = ENV.fetch("GITHUB_REPOSITORY", nil)
        github_ref = ENV.fetch("GITHUB_REF", nil)

        if github_ref.present? && github_repository.present? && %r{refs/pull/(\d+)/merge} =~ github_ref
          url = "https://github.com/#{github_repository}/pull/#{Regexp.last_match(1)}/checks"
        end

        github_sha = ENV.fetch("GITHUB_SHA", nil)
        if github_repository.blank? || github_sha.blank? || github_ref.blank?
          missing = %w[GITHUB_REPOSITORY GITHUB_SHA GITHUB_REF].select { |key| ENV[key].blank? }
          docker_flags = missing.map { |key| "--env #{key}" }.join(" ")
          if GitHub::Actions.env_set?
            odie <<~EOS
              Missing GitHub Actions environment variables: #{missing.join(", ")}
              If running in a container, pass them through to it:
                docker run #{docker_flags}
            EOS
          elsif ENV["CI"]
            onoe <<~EOS
              Unknown CI provider.
              If this is GitHub Actions in a container, pass its variables through to it:
                docker run #{docker_flags}
            EOS
          elsif @tap
            if @tap.git_repository.origin_branch_name
              diff_start_sha1 = rev_parse(origin_ref)
            else
              origin_ref = "HEAD"
              diff_start_sha1 = rev_parse("HEAD^")
            end
            diff_end_sha1 = current_sha1
          end
        elsif (tap = self.tap.presence) && tap.full_name.casecmp(github_repository)&.zero?
          # Use GitHub Actions variables for pull request jobs.
          if (base_ref = ENV.fetch("GITHUB_BASE_REF", nil)).present?
            unless tap.official?
              test git.to_s, "-C", repository.to_s, "fetch",
                   "origin", "+refs/heads/#{base_ref}"
            end
            origin_ref = "origin/#{base_ref}"
            diff_start_sha1 = rev_parse(origin_ref)
            diff_end_sha1 = github_sha
          # Use GitHub Actions variables for merge group jobs.
          elsif ENV.fetch("GITHUB_EVENT_NAME", nil) == "merge_group"
            origin_ref = "origin/main" if rev_parse(origin_ref).blank?
            diff_start_sha1 = rev_parse(origin_ref)
            raise UsageError, "Cannot resolve merge group base #{origin_ref}." if diff_start_sha1.blank?

            diff_end_sha1 = github_sha
          # Use GitHub Actions variables for branch jobs.
          else
            test git.to_s, "-C", repository.to_s, "fetch", "origin", "+#{github_ref}" unless tap.official?
            origin_ref = "origin/#{github_ref.gsub(%r{^refs/heads/}, "")}"
            diff_end_sha1 = diff_start_sha1 = github_sha
          end
        end

        if diff_start_sha1.present? && diff_end_sha1.present?
          merge_base_sha1 =
            Utils.safe_popen_read(git, "-C", repository, "merge-base",
                                  diff_start_sha1, diff_end_sha1).strip
          diff_start_sha1 = merge_base_sha1 if merge_base_sha1.present?
        elsif origin_ref == "HEAD"
          # A newly created tap can have a single commit and no remote.
          diff_start_sha1 = Utils.safe_popen_read(git, "-C", repository, "hash-object", "-t", "tree", File::NULL).chomp
        end

        diff_start_sha1 = current_sha1 if diff_start_sha1.blank?
        diff_end_sha1 = current_sha1 if diff_end_sha1.blank?

        [url, origin_ref, diff_start_sha1, diff_end_sha1]
      end
    end
  end
end
