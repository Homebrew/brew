# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Contributions
      sig {
        params(repository_refs: T::Hash[String, [Pathname, String]], to: String)
          .returns([T::Hash[String, String], T::Hash[String, T::Boolean], T::Hash[String, T.nilable(String)]])
      }
      def maintainer_report_users(repository_refs, to)
        brew_path, brew_ref = repository_refs.fetch("Homebrew/brew")
        require "utils/git"
        range_end = Date.iso8601(to).prev_day.iso8601
        period_end_ref = Utils.safe_popen_read(
          Utils::Git.git, "-C", brew_path, "rev-list", "-1", "--before=#{range_end}T23:59:59Z",
          brew_ref, "--", "README.md"
        ).strip
        odie "Could not find Homebrew/brew's README at the end of the reporting period." if period_end_ref.empty?

        user_names = T.let({}, T::Hash[String, String])
        lead_maintainers = T.let({}, T::Hash[String, T::Boolean])
        Utils.safe_popen_read(Utils::Git.git, "-C", brew_path, "show", "#{period_end_ref}:README.md")
             .dup
             .force_encoding(Encoding::UTF_8)
             .each_line do |line|
          lead = line.start_with?("Homebrew's [Lead Maintainers]")
          next if !lead &&
                  !line.start_with?("Homebrew's other Maintainers") &&
                  !line.start_with?("Homebrew's maintainers are")

          line.scan(%r{\[([^\]]+)\]\(https://github\.com/([A-Za-z\d-]+)\)}).each do |match|
            next unless match.is_a?(Array)

            name = match.fetch(0)
            user = match.fetch(1)
            user = MAINTAINER_USER_RENAMES.fetch(user.downcase, user)
            user_names[user] = name
            lead_maintainers[user.downcase] = true if lead
          end
        end
        odie "Could not read the maintainers from Homebrew/brew's README." if user_names.empty?

        if (users = args.user.presence)
          select_maintainers!(user_names, users, to:)
        end

        maintainer_count = Utils.pluralize("maintainer", user_names.length, include_count: true)
        $stderr.puts "Scanning contributions for #{maintainer_count}..."
        maintainer_since_dates = user_names.to_h do |user, name|
          [user, maintainer_since(brew_path, period_end_ref, user, name)]
        end
        [user_names, lead_maintainers, maintainer_since_dates]
      end

      sig { params(repository_path: Pathname, ref: String, user: String, name: String).returns(T.nilable(String)) }
      def maintainer_since(repository_path, ref, user, name)
        require "utils/git"

        git_log_format = [GIT_LOG_COMMIT_HASH_FORMAT, GIT_LOG_COMMITTER_DATE_SHORT_FORMAT]
                         .join(GIT_LOG_FIELD_SEPARATOR)
        candidates = ["https://github.com/#{user}", name].flat_map do |identity|
          Utils.safe_popen_read(
            Utils::Git.git, "-C", repository_path, "log", ref, "--fixed-strings",
            "-S#{identity}", "--format=#{git_log_format}", "--", "README.md"
          ).lines(chomp: true)
        end
        candidates.uniq!
        candidates.sort_by! { |candidate| candidate.split(GIT_LOG_FIELD_SEPARATOR, 2).fetch(1) }
        candidates.each do |candidate|
          commit, date = candidate.split(GIT_LOG_FIELD_SEPARATOR, 2)
          next if date.nil?

          readme = Utils.safe_popen_read(Utils::Git.git, "-C", repository_path, "show", "#{commit}:README.md")
          parent_readme = system_command(Utils::Git.git,
                                         args:         ["-C", repository_path, "show", "#{commit}^:README.md"],
                                         print_stderr: false).stdout
          return date if readme_mentions?(readme, user, name) && !readme_mentions?(parent_readme, user, name)
        end

        nil
      end

      private

      sig { params(user_names: T::Hash[String, String], users: T::Array[String], to: String).void }
      def select_maintainers!(user_names, users, to:)
        requested_usernames = users.to_h do |user|
          [user, github_username_for(user, to:)&.downcase]
        end
        unresolved_users = requested_usernames.filter_map { |user, username| user if username.nil? }
        odie "Could not resolve GitHub usernames for: #{Utils::Text.to_sentence(unresolved_users)}." \
          if unresolved_users.present?

        maintainer_usernames = user_names.keys.map(&:downcase)
        non_maintainers = requested_usernames.filter_map do |user, username|
          user if username && maintainer_usernames.exclude?(username)
        end
        unless non_maintainers.empty?
          odie "Not listed as #{Utils.pluralize("Maintainer", non_maintainers.length)} at the end of the " \
               "reporting period: #{Utils::Text.to_sentence(non_maintainers)}."
        end

        selected_usernames = requested_usernames.values.compact
        user_names.select! { |user| selected_usernames.include?(user.downcase) }
      end
    end
  end
end
