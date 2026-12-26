# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Contributions
      sig { params(user: String, to: String).returns(T.nilable(String)) }
      def github_username_for(user, to:)
        user = MAINTAINER_USER_RENAMES.fetch(user.downcase, user) if args.maintainer_report_csv
        return user unless user.include?("@")

        noreply_username = github_noreply_username(user)
        return github_username_for(noreply_username, to:) if noreply_username

        matches = cached_github_request(Array, "public-email", user, to, to:) do
          GitHub.search("users", "\"#{user}\" in:email").fetch("items", [])
        end
        if matches.one?
          login = matches.fetch(0)["login"]
          return login if login.is_a?(String)
        end

        opoo "Could not find a unique public GitHub account for #{user}; skipping GitHub PR searches."
        nil
      rescue GitHub::API::ValidationFailedError
        opoo "Could not search for a public GitHub account for #{user}; skipping GitHub PR searches."
        nil
      end

      sig { params(username: String, to: String).returns(T::Array[String]) }
      def github_identities_for_username(username, to:)
        profile = cached_github_request(Hash, "user-profile", username, to, to:) do
          GitHub::API.open_rest(GitHub.url_to("users", username))
        rescue GitHub::API::HTTPNotFoundError
          {}
        end
        aliases = if args.maintainer_report_csv
          MAINTAINER_USER_RENAMES.filter_map { |former, current| former if current.casecmp?(username) }
        else
          []
        end
        [username, *aliases, profile["name"], profile["email"]].compact
      end

      # Returns the block's result, caching it as JSON for completed periods and waiting out rate limits.
      # `type` is the JSON class the block returns so unexpected cached data is discarded rather than returned.
      sig {
        type_parameters(:U).params(
          type:      T::Class[T.type_parameter(:U)],
          key_parts: String,
          to:        String,
          block:     T.proc.returns(T.type_parameter(:U)),
        ).returns(T.type_parameter(:U))
      }
      def cached_github_request(type, *key_parts, to:, &block)
        cache_path = if Date.iso8601(to) <= Date.today
          # NUL cannot appear in usernames, repositories or dates so joining with it keeps key parts distinct.
          cache_key = ["1", *key_parts].join("\0")
          HOMEBREW_CACHE/"contributions--#{Digest::SHA256.hexdigest(cache_key)}.json"
        end
        if cache_path&.file?
          begin
            cached = JSON.parse(cache_path.read)
            return cached if cached.is_a?(type)

            opoo "Deleting contributions cache #{cache_path} containing #{cached.class} rather than #{type}."
          rescue JSON::ParserError, Errno::ENOENT => e
            opoo "Deleting unreadable contributions cache #{cache_path}: #{e}"
          end
          cache_path.unlink if cache_path.exist?
        end

        rate_limit_retries = 0
        result = begin
          yield
        rescue GitHub::API::RateLimitExceededError => e
          minimum = 1
          if e.resource == "secondary"
            raise if rate_limit_retries >= MAX_RATE_LIMIT_RETRIES

            minimum = SECONDARY_RATE_LIMIT_DELAY * (2**rate_limit_retries).to_i
            rate_limit_retries += 1
          end
          GitHub::API.sleep_for_rate_limit(e, minimum:)
          retry
        end
        if cache_path
          HOMEBREW_CACHE.mkpath
          cache_path.atomic_write(JSON.generate(result))
        end
        result
      end

      private

      sig {
        params(name: String, email: String, identity_users: T::Hash[String, String]).returns(T.nilable(String))
      }
      def user_for_git_identity(name, email, identity_users)
        noreply_username = github_noreply_username(email)
        identity_users[email.downcase] ||
          (identity_users[noreply_username.downcase] if noreply_username) ||
          identity_users[name.strip.downcase]
      end

      # Only GitHub no-reply addresses embed a username; other emails' local parts are not identities.
      sig { params(email: String).returns(T.nilable(String)) }
      def github_noreply_username(email)
        email[/\A(?:\d+\+)?([^@]+)@users\.noreply\.github\.com\z/i, 1]
      end
    end
  end
end
