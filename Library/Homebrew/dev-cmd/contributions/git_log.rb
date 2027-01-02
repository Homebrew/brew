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
        counts = users.transform_values { empty_contribution_counts }
        identity_users = git_identity_users(users, github_identities)
        merger_identities = args.maintainer_report_csv ? identity_users.dup : identity_users
        records = git_log_records(output)
        record_identities = records.to_h do |fields|
          [fields.fetch(:commit_hash), fields.fetch_values(:author_name, :author_email)]
        end

        merges = pull_request_merges(records)

        # Resolve identities for each commit based on the author and committer information
        resolve_merge_identities(identity_users, record_identities, merges)

        # Map commit SHAs to their respective authors based on identity resolution
        commit_authors = records.to_h do |fields|
          commit_coauthors(fields, identity_users).each do |user|
            increment_contribution_count(counts.fetch(user), :coauthor)
          end

          [fields.fetch(:commit_hash), user_for_git_identity(
            fields.fetch(:author_name), fields.fetch(:author_email), identity_users
          )]
        end

        merges.each do |fields, source_commit, pull_request_id, source_owner|
          merger = user_for_git_identity(fields.fetch(:author_name), fields.fetch(:author_email), merger_identities)
          author = identity_users[source_owner] || commit_authors[source_commit]
          if author
            increment_contribution_count(counts.fetch(author), :merged_pr_author)
            authored_pull_requests.fetch(author) << pull_request_id if authored_pull_requests
          end
          if merger
            increment_contribution_count(counts.fetch(merger), :merged_pr_merger)
            merger_pull_requests.fetch(merger) << pull_request_id if merger_pull_requests
          end
          [author, merger].compact.uniq.each do |user|
            increment_contribution_count(counts.fetch(user), :merged_pr)
            merged_pull_requests.fetch(user) << pull_request_id if merged_pull_requests
          end
        end

        counts
      end

      private

      sig {
        params(identity_users: T::Hash[String, String], record_identities: T::Hash[String, [String, String]],
               merges: T::Array[[T::Hash[Symbol, String], String, String, String]])
          .void
      }
      def resolve_merge_identities(identity_users, record_identities, merges)
        merges.each do |_, source_commit, _, source_owner|
          user = identity_users[source_owner]
          source_identity = record_identities[source_commit]
          next if user.nil? || source_identity.nil?

          name, email = source_identity
          identity_users[name.strip.downcase] ||= user
          identity_users[email.downcase] ||= user
        end
      end

      sig { returns(T::Hash[Symbol, Integer]) }
      def empty_contribution_counts
        CONTRIBUTION_TYPES.transform_values { 0 }
      end

      sig { params(output: String).returns(T::Array[T::Hash[Symbol, String]]) }
      def git_log_records(output)
        output.split(GIT_LOG_RECORD_SEPARATOR).filter_map do |record|
          values = record.strip.split(GIT_LOG_FIELD_SEPARATOR, GIT_LOG_FIELDS.length)
          next if values.length != GIT_LOG_FIELDS.length

          GIT_LOG_FIELDS.to_h { |field, index| [field, values.fetch(index)] }
        end
      end

      sig {
        params(fields: T::Hash[Symbol, String], identity_users: T::Hash[String, String])
          .returns(T::Array[String])
      }
      def commit_coauthors(fields, identity_users)
        # Coauthor contributions with "Co-authored-by" in body
        coauthors = fields.fetch(:commit_message)
                          .scan(/^Co-authored-by:\s*(.*?)\s*<([^>]+)>/i)
                          .filter_map do |match|
          next unless match.is_a?(Array)

          user_for_git_identity(match.fetch(0), match.fetch(1), identity_users)
        end

        # Coauthor information from amended commit fields
        if fields.fetch_values(:author_name, :author_email) !=
           fields.fetch_values(:committer_name, :committer_email)
          coauthor = user_for_git_identity(
            fields.fetch(:committer_name), fields.fetch(:committer_email), identity_users
          )
          coauthors << coauthor if coauthor
        end
        coauthors.uniq
      end

      sig {
        params(records: T::Array[T::Hash[Symbol, String]])
          .returns(T::Array[[T::Hash[Symbol, String], String, String, String]])
      }
      def pull_request_merges(records)
        records.filter_map do |fields|
          parents = fields.fetch(:parent_hashes).split
          next if parents.length < 2

          match = fields.fetch(:commit_message).match(%r{\AMerge pull request #(\d+) from ([^/\s]+)/})
          next unless match

          pull_request_id, source_owner = match.captures
          next if pull_request_id.nil? || source_owner.nil?

          [fields, parents.fetch(1), pull_request_id, source_owner.downcase]
        end
      end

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
