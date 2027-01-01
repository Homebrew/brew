# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class PrPull
      private

      sig {
        params(
          user:         String,
          repo:         String,
          pull_request: String,
          head_sha:     String,
          path:         T.any(String, Pathname),
          commits:      T.nilable(T::Array[String]),
        ).void
      }
      def cherry_pick_pr!(user, repo, pull_request, head_sha:, path: ".", commits: nil)
        if args.dry_run?
          puts <<~EOS
            git fetch --force origin +refs/pull/#{pull_request}/head
            git merge-base HEAD FETCH_HEAD
            git cherry-pick --ff --allow-empty $merge_base..FETCH_HEAD
          EOS
          return
        end

        commits ||= GitHub.pull_request_commits(user, repo, pull_request)
        pull_request_head_sha = commits.fetch(-1).downcase
        if pull_request_head_sha != head_sha
          odie "Pull request ##{pull_request} is at #{pull_request_head_sha} but expected #{head_sha}."
        end

        SystemCommand.safe_system "git", "-C", path, "fetch", "--quiet", "--force", "origin", commits.last
        commit_count = Utils.pluralize("commit", commits.count, include_count: true)
        ohai "Using #{commit_count} from ##{pull_request}"
        original_commit = Utils.safe_popen_read("git", "-C", path, "rev-parse", "--verify", "HEAD").chomp
        Utils::Git.cherry_pick!(path, "--ff", "--allow-empty", *commits, verbose: args.verbose?,
                                                                         resolve: args.resolve?)

        # Changes that cancel out on the pull request branch may survive a replay onto a newer base.
        merge = SystemCommand.run("git", args: ["-C", path, "merge-tree", "--write-tree", original_commit, head_sha])
        reason = case merge.exit_status
        when 0
          return if Utils.popen_read("git", "-C", path, "rev-parse", "--verify", "HEAD^{tree}") == merge.stdout &&
                    $CHILD_STATUS.success?

          "The cherry-picked tree does not match the merge of pull request ##{pull_request}. " \
            "Check that the target branch is up to date."
        when 1
          "Pull request ##{pull_request} conflicts with the target branch."
        else
          "Could not compute the merge of pull request ##{pull_request} (this needs Git 2.38 or later)."
        end

        SystemCommand.safe_system "git", "-C", path, "reset", "--keep", original_commit
        odie reason
      end

      sig { params(tap: Tap, original_commit: String, labels: T::Array[String]).returns(T::Boolean) }
      def formulae_need_bottles?(tap, original_commit, labels)
        return false if args.dry_run?

        return false if labels.include?("CI-syntax-only") || labels.include?("CI-no-bottles")

        formulae = Utils.popen_read("git", "-C", tap.path, "diff-tree",
                                    "-r", "--name-only", "--diff-filter=AM",
                                    original_commit, "HEAD", "--", tap.formula_dir)
                        .lines(chomp: true)
                        .filter_map do |line|
          next unless tap.formula_file?(line)

          name = "#{tap.name}/#{File.basename(line, ".*")}"
          if line.end_with?(".rb") && Homebrew::EnvConfig.disable_load_formula?
            opoo "Can't check if updated bottles are necessary as `$HOMEBREW_DISABLE_LOAD_FORMULA` is set"
            next
          end
          Formulary.resolve(name)
        end
        casks = Utils.popen_read("git", "-C", tap.path, "diff-tree",
                                 "-r", "--name-only", "--diff-filter=AM",
                                 original_commit, "HEAD", "--", tap.cask_dir)
                     .lines(chomp: true)
                     .filter_map do |line|
          next unless tap.cask_file?(line)

          name = "#{tap.name}/#{File.basename(line, ".*")}"
          begin
            Cask::CaskLoader.load(name)
          rescue Cask::CaskUnavailableError
            nil
          end
        end
        (formulae + casks).any? do |f|
          !f.instance_of?(Cask::Cask)
        end
      end

      sig { params(repo: String, pull_request: String).void }
      def pr_check_conflicts(repo, pull_request)
        long_build_pr_files = GitHub.issues(
          repo:, state: "open", labels: "no long build conflict",
        ).each_with_object({}) do |long_build_pr, hash|
          next unless long_build_pr.key?("pull_request")

          number = long_build_pr["number"]
          next if number == pull_request.to_i

          GitHub.get_pull_request_changed_files(repo, number).each do |file|
            key = file["filename"]
            hash[key] ||= []
            hash[key] << number
          end
        end

        return if long_build_pr_files.blank?

        this_pr_files = GitHub.get_pull_request_changed_files(repo, pull_request)

        conflicts = this_pr_files.each_with_object({}) do |file, hash|
          filename = file["filename"]
          next unless long_build_pr_files.key?(filename)

          long_build_pr_files[filename].each do |pr_number|
            key = "#{repo}/pull/#{pr_number}"
            hash[key] ||= []
            hash[key] << filename
          end
        end

        return if conflicts.blank?

        # Raise an error, display the conflicting PR. For example:
        # Error: You are trying to merge a pull request that conflicts with a long running build in:
        # {
        #   "homebrew-core/pull/98809": [
        #    "Formula/icu4c.rb",
        #    "Formula/node@10.rb"
        #   ]
        # }
        odie <<~EOS
          You are trying to merge a pull request that conflicts with a long running build in:
          #{JSON.pretty_generate(conflicts)}
        EOS
      end
    end
  end
end
