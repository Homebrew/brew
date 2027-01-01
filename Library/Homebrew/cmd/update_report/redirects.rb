# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class UpdateReport
      sig { void }
      def apply_redirected_remotes
        redirected_remotes_file = ENV.fetch("HOMEBREW_REDIRECTED_REMOTES_FILE", nil)
        redirected_remotes_path = Pathname(redirected_remotes_file) if redirected_remotes_file.present?
        return unless redirected_remotes_path&.file?

        process_redirects(redirected_remotes_path)
      end

      # update.sh may already have merged redirected content, so roll back every denied tap.
      sig { params(tap: Tap, old_repository_var_suffix: String).returns(T.nilable(String)) }
      def rollback_redirect(tap, old_repository_var_suffix)
        before_revision = ENV.fetch("HOMEBREW_UPDATE_BEFORE#{old_repository_var_suffix}", nil)
        return if !before_revision&.match?(Reporter::REVISION_REGEX) || !tap.installed?

        begin
          git_args = ["-C", tap.path.to_s]
          branch = ENV.fetch("HOMEBREW_UPDATE_BRANCH#{old_repository_var_suffix}", nil).presence ||
                   tap.git_repository.origin_branch_name
          raise "Cannot identify the updated branch for #{tap.name}." if branch.blank?

          updated_branch_checked_out, local_changes = local_changes_on_branch(git_args, branch)
          stash_before, stash_after = stash_local_changes(tap, git_args) if local_changes
          if updated_branch_checked_out
            SystemCommand.safe_system "git", *git_args, "reset", "--hard", "-q", before_revision
          else
            SystemCommand.safe_system "git", *git_args, "update-ref", "refs/heads/#{branch}",
                                      before_revision
          end
          SystemCommand.safe_system "git", *git_args, "update-ref", "refs/remotes/origin/#{branch}",
                                    before_revision
          if local_changes && !SystemCommand.run("git", args: [*git_args, "-c", "core.hooksPath=#{File::NULL}",
                                                               "stash", "pop", "-q"]).success?
            stash_message = "Could not restore local changes for #{tap.name}. " \
                            "Rollback stash #{stash_after} contains the interrupted working tree. "
            stash_message << if stash_before.present?
              "Earlier stash #{stash_before} may contain prior edits; " \
                "inspect both before applying either."
            else
              "Inspect it before applying."
            end
          end
        rescue => e
          "Could not roll back #{tap.name}: #{e.message}\n" \
          "Pre-update revision: #{before_revision}.\n" \
          "Inspect its Git state and stash. " \
          "After saving local changes, run " \
          "`git -C #{tap.path.to_s.shellescape} reset --hard #{before_revision}` " \
          "only if the updated branch is checked out."
        end
      end

      private

      sig { params(redirected_remotes_path: Pathname).void }
      def process_redirects(redirected_remotes_path)
        denied_redirects = []
        redirected_paths = []
        redirected_remotes_path.each_line do |line|
          tap_path, redirected_remote = line.chomp.split("\t", 2)
          next if tap_path.blank? || redirected_remote.blank?
          next unless (tap = Tap.from_path(tap_path))
          next if redirected_paths.include?(tap_path)

          redirected_paths << tap_path
          old_repository_var_suffix = tap.repository_var_suffix
          begin
            tap.apply_redirected_remote!(redirected_remote, quiet: args.quiet?)
          rescue TapRedirectNotAllowedError => e
            denied_redirects << e.message
            if (rollback_error = rollback_redirect(tap, old_repository_var_suffix))
              denied_redirects << rollback_error
            end
            next
          end
          new_repository_var_suffix = tap.repository_var_suffix
          next if old_repository_var_suffix == new_repository_var_suffix

          ["HOMEBREW_UPDATE_BEFORE", "HOMEBREW_UPDATE_AFTER"].each do |prefix|
            old_var = "#{prefix}#{old_repository_var_suffix}"
            old_value = ENV.fetch(old_var, nil)
            next if old_value.blank?

            ENV["#{prefix}#{new_repository_var_suffix}"] ||= old_value
          end
        end
        odie denied_redirects.join("\n\n") if denied_redirects.any?
      ensure
        redirected_remotes_path.unlink if redirected_remotes_path.exist?
      end

      sig { params(tap: Tap, git_args: T::Array[String]).returns([String, String]) }
      def stash_local_changes(tap, git_args)
        if Utils.popen_read("git", *git_args, "ls-files", "-u").present?
          SystemCommand.safe_system "git", *git_args, "reset", "--mixed", "-q"
        end
        stash_before = Utils.popen_read("git", *git_args, "rev-parse", "-q", "--verify",
                                        "refs/stash").chomp
        SystemCommand.safe_system "git", *git_args, "-c", "core.hooksPath=#{File::NULL}",
                                  "stash", "push", "--include-untracked", "-q"
        stash_after = Utils.popen_read("git", *git_args, "rev-parse", "-q", "--verify",
                                       "refs/stash").chomp
        if stash_after == stash_before
          raise "Could not stash local changes in #{tap.path} before redirect rollback."
        end

        [stash_before, stash_after]
      end

      sig { params(git_args: T::Array[String], branch: String).returns([T::Boolean, T::Boolean]) }
      def local_changes_on_branch(git_args, branch)
        current_branch = Utils.popen_read("git", *git_args, "symbolic-ref", "--short", "-q",
                                          "HEAD").chomp
        updated_branch_checked_out = current_branch.blank? || current_branch == branch
        local_changes = updated_branch_checked_out &&
                        Utils.popen_read("git", *git_args, "status", "--porcelain",
                                         "--untracked-files=all").present?
        [updated_branch_checked_out, local_changes]
      end
    end
  end
end
