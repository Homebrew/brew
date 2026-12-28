# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Contributions
      sig {
        params(
          output:                 String,
          users:                  T::Hash[String, String],
          github_identities:      T.nilable(T::Hash[String, T::Array[String]]),
          authored_pull_requests: T.nilable(T::Hash[String, T::Set[String]]),
          merged_pull_requests:   T.nilable(T::Hash[String, T::Set[String]]),
          merger_pull_requests:   T.nilable(T::Hash[String, T::Set[String]]),
        )
          .returns(T::Hash[String, T::Hash[Symbol, Integer]])
      }
      def parse_git_log(output, users, github_identities: nil, authored_pull_requests: nil, merged_pull_requests: nil,
                        merger_pull_requests: nil)
        counts = users.to_h do |user, _|
          [user, CONTRIBUTION_TYPES.keys.to_h { |type| [type, 0] }]
        end
        identity_users = git_identity_users(users, github_identities)
        merger_identities = args.maintainer_report_csv ? identity_users.dup : identity_users
        records = output.split(GIT_LOG_RECORD_SEPARATOR).filter_map do |record|
          values = record.strip.split(GIT_LOG_FIELD_SEPARATOR, GIT_LOG_FIELDS.length)
          next if values.length != GIT_LOG_FIELDS.length

          GIT_LOG_FIELDS.to_h { |field, index| [field, values.fetch(index)] }
        end
        record_identities = records.to_h do |fields|
          [fields.fetch(:commit_hash), [fields.fetch(:author_name), fields.fetch(:author_email)]]
        end

        # Resolve identities for each commit based on the author and committer information
        records.each do |fields|
          parents = fields.fetch(:parent_hashes).split
          source_owner = fields.fetch(:commit_message)[%r{\AMerge pull request #\d+ from ([^/\s]+)/}, 1]
          next if parents.length < 2 || source_owner.nil?

          user = identity_users[source_owner.downcase]
          source_identity = record_identities[parents.fetch(1)]
          next if user.nil? || source_identity.nil?

          name, email = source_identity
          identity_users[name.strip.downcase] ||= user
          identity_users[email.downcase] ||= user
        end

        # Map commit SHAs to their respective authors based on identity resolution
        commit_authors = records.to_h do |fields|
          # Coauthor contributions with "Co-authored-by" in body
          coauthors = fields.fetch(:commit_message)
                            .scan(/^Co-authored-by:\s*(.*?)\s*<([^>]+)>/i)
                            .filter_map do |match|
            next unless match.is_a?(Array)

            user_for_git_identity(match.fetch(0), match.fetch(1), identity_users)
          end

          # Coauthor information from amended commit fields
          if [fields.fetch(:author_name), fields.fetch(:author_email)] !=
             [fields.fetch(:committer_name), fields.fetch(:committer_email)]
            coauthor = user_for_git_identity(
              fields.fetch(:committer_name), fields.fetch(:committer_email), identity_users
            )
            coauthors << coauthor if coauthor
          end

          # Increment coauthor contribution counts
          coauthors.uniq.each do |user|
            increment_contribution_count(counts.fetch(user), :coauthor)
          end

          [fields.fetch(:commit_hash), user_for_git_identity(
            fields.fetch(:author_name), fields.fetch(:author_email), identity_users
          )]
        end

        records.each do |fields|
          parents = fields.fetch(:parent_hashes).split
          pull_request = fields.fetch(:commit_message).match(%r{\AMerge pull request #(\d+) from ([^/\s]+)/})
          next if parents.length < 2 || pull_request.nil?

          merger = user_for_git_identity(fields.fetch(:author_name), fields.fetch(:author_email), merger_identities)
          pull_request_id = pull_request[1]
          source_owner = pull_request[2]
          next if pull_request_id.nil? || source_owner.nil?

          author = identity_users[source_owner.downcase] || commit_authors[parents.fetch(1)]
          if author
            increment_contribution_count(counts.fetch(author), :merged_pr_author)
            authored_pull_requests&.fetch(author)&.add(pull_request_id)
          end
          if merger
            increment_contribution_count(counts.fetch(merger), :merged_pr_merger)
            merger_pull_requests&.fetch(merger)&.add(pull_request_id)
          end
          [author, merger].compact.uniq.each do |user|
            increment_contribution_count(counts.fetch(user), :merged_pr)
            merged_pull_requests&.fetch(user)&.add(pull_request_id)
          end
        end

        counts
      end

      private

      sig {
        params(users: T::Hash[String, String], github_identities: T.nilable(T::Hash[String, T::Array[String]]))
          .returns(T::Hash[String, String])
      }
      def git_identity_users(users, github_identities)
        identity_users = T.let({}, T::Hash[String, String])
        users.each do |user, name|
          identity_users[user.downcase] = user
          identity_users[name.downcase] = user
        end
        # GitHub profile names are not unique so only match those belonging to one requested user.
        github_identity_users = T.let({}, T::Hash[String, T.nilable(String)])
        github_identities&.each do |user, identities|
          identities.map(&:downcase).uniq.each do |identity|
            github_identity_users[identity] = github_identity_users.key?(identity) ? nil : user
          end
        end
        github_identity_users.each do |identity, user|
          identity_users[identity] ||= user if user
        end
        identity_users
      end
    end
  end
end
