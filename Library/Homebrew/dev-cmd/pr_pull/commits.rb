# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class PrPull
      # Separates a commit message into subject, body and trailers.
      sig { params(message: String).returns([String, String, String]) }
      def separate_commit_message(message)
        first_line = message.lines.first
        return ["", "", ""] unless first_line

        # Skip the subject and separate lines that look like trailers (e.g. "Co-authored-by")
        # from lines that look like regular body text.
        trailers, body = message.lines.drop(1).partition { |s| s.match?(/^[a-z-]+-by:/i) }

        trailers = trailers.uniq.join.strip
        body = body.join.strip.gsub(/\n{3,}/, "\n\n")

        [first_line.strip, body, trailers]
      end

      sig { params(git_repo: GitRepository, pull_request: T.nilable(String), dry_run: T::Boolean).void }
      def signoff!(git_repo, pull_request: nil, dry_run: false)
        msg = git_repo.commit_message
        return if msg.blank?

        subject, body, trailers = separate_commit_message(msg)

        if pull_request
          # This is a tap pull request and approving reviewers should also sign-off.
          tap = Tap.from_path(git_repo.pathname)
          raise ArgumentError, "#{git_repo.pathname} is not in a tap" if tap.nil?

          review_trailers = GitHub.repository_approved_reviews(tap.user, tap.full_repository, pull_request).map do |r|
            "Signed-off-by: #{r["name"]} <#{r["email"]}>"
          end
          trailers = trailers.lines.concat(review_trailers).map(&:strip).uniq.join("\n")

          # Append the close message as well, unless the commit body already includes it.
          close_message = "Closes ##{pull_request}."
          body.concat("\n\n#{close_message}") unless body.include?(close_message)
        end

        git_args = Utils::Git.git, "-C", git_repo.pathname, "commit", "--amend", "--signoff", "--allow-empty",
                   "--quiet", "--message", subject, "--message", body, "--message", trailers

        if dry_run
          puts(*git_args)
        else
          SystemCommand.safe_system(*git_args)
        end
      end

      sig { params(tap: Tap, subject_name: String, subject_path: Pathname, content: String).returns(T.untyped) }
      def get_package(tap, subject_name, subject_path, content)
        return if content.empty?

        if subject_path.to_s.start_with?("#{tap.cask_dir}/")
          Homebrew::Trust.require_trusted_cask!(subject_name, subject_path, tap:)

          return begin
            Cask::CaskLoader.from_content(content.dup, path: subject_path)
          rescue Cask::CaskUnavailableError
            nil
          end
        end

        begin
          Formulary.from_contents(subject_name, subject_path, content, :stable)
        rescue FormulaUnavailableError
          nil
        end
      end

      sig {
        params(old_contents: String, new_contents: String, subject_path: T.any(String, Pathname),
               reason: T.nilable(String)).returns(String)
      }
      def determine_bump_subject(old_contents, new_contents, subject_path, reason: nil)
        subject_path = Pathname(subject_path)
        tap          = Tap.from_path(subject_path)
        raise ArgumentError, "#{subject_path} is not in a tap" if tap.nil?

        subject_name = subject_path.stem
        is_cask      = subject_path.to_s.start_with?("#{tap.cask_dir}/")
        name         = is_cask ? "cask" : "formula"

        new_package = get_package(tap, subject_name, subject_path, new_contents)

        return "#{subject_name}: delete #{reason}".strip if new_package.blank?

        old_package = get_package(tap, subject_name, subject_path, old_contents)

        if old_package.blank?
          "#{subject_name} #{new_package.version} (new #{name})"
        elsif old_package.version != new_package.version
          "#{subject_name} #{new_package.version}"
        elsif !is_cask && old_package.revision != new_package.revision
          "#{subject_name}: revision #{reason}".strip
        elsif is_cask && old_package.sha256 != new_package.sha256
          "#{subject_name}: checksum update #{reason}".strip
        else
          rebuild_reason = reason || "rebuild"
          "#{subject_name}: #{rebuild_reason}".strip
        end
      end

      # Cherry picks a single commit that modifies a single file.
      # Potentially rewords this commit using {determine_bump_subject}.
      sig {
        params(commit: String, file: String, git_repo: GitRepository, reason: T.nilable(String), verbose: T::Boolean,
               resolve: T::Boolean).void
      }
      def reword_package_commit(commit, file, git_repo:, reason: "", verbose: false, resolve: false)
        package_file = git_repo.pathname / file
        package_name = package_file.stem

        odebug "Cherry-picking #{package_file}: #{commit}"
        Utils::Git.cherry_pick!(git_repo.to_s, commit, verbose:, resolve:)

        old_package = Utils::Git.file_at_commit(git_repo.to_s, file, "HEAD^")
        new_package = Utils::Git.file_at_commit(git_repo.to_s, file, "HEAD")

        bump_subject = determine_bump_subject(old_package, new_package, package_file, reason:).strip
        msg = git_repo.commit_message
        return if msg.blank?

        subject, body, trailers = separate_commit_message(msg)

        if subject != bump_subject && !subject.start_with?("#{package_name}:")
          SystemCommand.safe_system("git", "-C", git_repo.pathname, "commit", "--amend", "-q",
                                    "-m", bump_subject, "-m", subject, "-m", body, "-m", trailers)
          ohai bump_subject
        else
          ohai subject
        end
      end
    end
  end
end
