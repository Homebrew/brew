# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class PrPull
      # Cherry picks multiple commits that each modify a single file.
      # Words the commit according to {determine_bump_subject} with the body
      # corresponding to all the original commit messages combined.
      sig {
        params(commits: T::Array[String], file: String, git_repo: GitRepository, reason: T.nilable(String),
               verbose: T::Boolean, resolve: T::Boolean).void
      }
      def squash_package_commits(commits, file, git_repo:, reason: "", verbose: false, resolve: false)
        odebug "Squashing #{file}: #{commits.join " "}"

        # Format commit messages into something similar to `git fmt-merge-message`.
        # * subject 1
        # * subject 2
        #   optional body
        # * subject 3
        messages = []
        trailers = []
        commits.each do |commit|
          msg = git_repo.commit_message(commit)
          next if msg.blank?

          subject, body, trailer = separate_commit_message(msg)
          body = body.lines.map { |line| "  #{line.strip}" }.join("\n")
          messages << "* #{subject}\n#{body}".strip
          trailers << trailer
        end

        # Get the set of authors in this series.
        authors = Utils.safe_popen_read("git", "-C", git_repo.pathname, "show", "--no-patch", "--pretty=%an <%ae>",
                                        args: commits).lines.map(&:strip).uniq.compact

        # Get the author and date of the first commit of this series, which we use for the squashed commit.
        original_author = authors.shift
        original_date = Utils.safe_popen_read "git", "-C", git_repo.pathname, "show", "--no-patch", "--pretty=%ad",
                                              commits.first

        # Generate trailers for coauthors and combine them with the existing trailers.
        co_author_trailers = authors.map { |au| "Co-authored-by: #{au}" }
        trailers = [trailers + co_author_trailers].flatten.uniq.compact

        # Apply the patch series but don't commit anything yet.
        Utils::Git.cherry_pick!(git_repo.pathname, "--no-commit", *commits, verbose:, resolve:)

        # Determine the bump subject by comparing the original state of the tree to its current state.
        package_file = git_repo.pathname / file
        old_package = Utils::Git.file_at_commit(git_repo.pathname, file, "#{commits.first}^")
        new_package = package_file.read
        bump_subject = determine_bump_subject(old_package, new_package, package_file, reason:)

        # Commit with the new subject, body and trailers.
        SystemCommand.safe_system("git", "-C", git_repo.pathname, "commit", "--quiet",
                                  "-m", bump_subject, "-m", messages.join("\n"), "-m", trailers.join("\n"),
                                  "--author", original_author, "--date", original_date, "--", file)
        ohai bump_subject
      end

      sig {
        params(original_commit: String, tap: Tap, reason: T.nilable(String), verbose: T::Boolean, resolve: T::Boolean,
               cherry_picked: T::Boolean, replayed_onto: T.nilable(String)).void
      }
      def autosquash!(original_commit, tap:, reason: "", verbose: false, resolve: false, cherry_picked: false,
                      replayed_onto: nil)
        reset_mode = "--keep"
        git_repo = tap.git_repository
        original_head = git_repo.head_ref

        # Validate the whole series before resetting the branch or loading any packages.
        files_to_commits = T.let({}, T::Hash[String, T::Array[String]])
        Utils.safe_popen_read("git", "-C", tap.path, "rev-list", "--reverse", "--parents",
                              "#{original_commit}..HEAD").each_line do |line|
          commit, parent = commit_and_parent(line)

          files = Utils.safe_popen_read("git", "-C", tap.path, "diff-tree", "-r", "--no-renames",
                                        "--name-only", "-z", parent, commit).split("\0")
          unless files.one?
            odie <<~EOS
              Autosquash requires each commit to modify exactly one file.
                Commit: #{commit}
                Files:  #{files.join " "}
            EOS
          end

          file = files.fetch(0)
          if File.extname(file) != ".rb" ||
             !(tap.path/file).to_s.start_with?("#{tap.formula_dir}/", "#{tap.cask_dir}/")
            odie <<~EOS
              Autosquash can only squash commits that modify formula or cask files.
                File:   #{file}
                Commit: #{commit}
            EOS
          end

          (files_to_commits[file] ||= []) << commit
        end

        # Reset to state before cherry-picking.
        SystemCommand.safe_system "git", "-C", tap.path, "reset", "--keep", original_commit
        # Only the replay stages changes from here on, so `--merge` discards those and keeps local edits.
        # `--keep` would leave a squash that was applied but not committed in the working tree.
        reset_mode = "--merge"

        files_to_commits.each do |file, file_commits|
          if file_commits.one?
            reword_package_commit(file_commits.fetch(0), file, git_repo:, reason:, verbose:, resolve:)
          else
            squash_package_commits(file_commits, file, git_repo:, reason:, verbose:, resolve:)
          end
        end
      rescue SystemExit
        # A rejected series has already been replayed onto the target branch.
        SystemCommand.safe_system "git", "-C", tap.path, "reset", reset_mode, replayed_onto if replayed_onto
        raise
      rescue
        system "git", "-C", tap.path.to_s, "cherry-pick", "--abort" if cherry_picked
        if (restore_commit = replayed_onto || original_head)
          opoo "Autosquash encountered an error; resetting to original state at #{restore_commit}"
          SystemCommand.safe_system "git", "-C", tap.path, "reset", reset_mode, restore_commit
        end
        raise
      end

      private

      sig { params(line: String).returns([String, String]) }
      def commit_and_parent(line)
        commit, parent, second_parent = line.split
        odie "Autosquash cannot squash merge commit #{commit}." if second_parent
        odie "Autosquash requires a parent for each commit." if !commit || !parent
        [commit, parent]
      end
    end
  end
end
