# typed: strict
# frozen_string_literal: true

module Utils
  module Analytics
    class API
      sig { params(repository: String, from: String, to: String).returns(T::Hash[String, T.any(String, Integer)]) }
      def github_activity(repository, from:, to:)
        cache = HOMEBREW_CACHE/"analytics/github/#{repository}/#{from}-#{to}.json"
        cached = cached_activity(cache, to)
        return cached if cached
        if from >= to
          return { "pull_requests_opened" => 0, "issues_opened" => 0,
                   "github_fetched_at" => Time.now.utc.iso8601, "github_queries" => 0 }
        end

        raise "Repository analytics require the GitHub API" if Homebrew::EnvConfig.no_github_api?

        # Share spare requests across repositories, reserving two searches for fallback.
        budget = 4 + @github_query_credit
        requests = 0
        previous = cache.dirname.glob("#{from}-*.json").sort.rfind do |path|
          cutoff = path.basename.to_s.delete_prefix("#{from}-").delete_suffix(".json")
          cutoff < to && JSON.parse(path.read).fetch("github_fetched_at") >= cutoff
        end
        if previous && Date.iso8601(from).year == Date.iso8601(to).year
          cutoff = previous.basename.to_s.delete_prefix("#{from}-").delete_suffix(".json")
          records = {}
          1.upto(budget - 2) do |page|
            entries = GitHub::API.open_rest("https://api.github.com/repos/#{repository}/issues?" \
                                            "state=all&sort=created&direction=desc&per_page=100&page=#{page}" \
                                            "&since=#{cutoff}T00:00:00Z")
            requests += 1
            entries.each do |entry|
              date = entry.fetch("created_at")
              next if date < cutoff || date >= to

              records[entry.fetch("number")] = entry.key?("pull_request") ? "pull_requests_opened" : "issues_opened"
            end
            next if entries.length >= 100 && entries.last.fetch("created_at") >= cutoff

            counts = JSON.parse(previous.read).slice("pull_requests_opened", "issues_opened")
            records.values.tally.each { |metric, count| counts[metric] += count }
            counts.merge!("github_fetched_at" => Time.now.utc.iso8601, "github_queries" => requests,
                          "github_method" => "incremental list")
            @github_query_credit = budget - requests
            cache.atomic_write(JSON.generate(counts))
            return counts
          end
        end

        counts = search_activity(repository, from, to, requests)
        @github_query_credit = budget - requests - 2
        cache.dirname.mkpath
        cache.atomic_write(JSON.generate(counts))
        counts
      end

      sig { params(repository: String).returns(T::Array[String]) }
      def repository_advisories(repository)
        cache = HOMEBREW_CACHE/"analytics/github/#{repository}/advisories.json"
        if cache.exist?
          cached = JSON.parse(cache.read)
          return cached.fetch("dates") if cached.fetch("fetched_at").start_with?(Time.now.utc.strftime("%F"))
        end

        raise "Advisory analytics require the GitHub API" if Homebrew::EnvConfig.no_github_api?

        endpoint = "https://api.github.com/repos/#{repository}/security-advisories?"
        url = "#{endpoint}state=published&per_page=100"
        dates = T.let([], T::Array[String])
        loop do
          advisories, headers = GitHub::API.open_rest(url, return_headers: true)
          dates.concat(advisories.map { |advisory| Date.iso8601(advisory.fetch("published_at")).iso8601 })
          next_url = String(headers)[/^link:.*?<([^>]+)>;\s*rel="next"/i, 1]
          break if next_url.nil?
          if next_url == url || (!next_url.start_with?(endpoint) &&
                                !next_url.match?(%r{\Ahttps://api\.github\.com/repositories/\d+/security-advisories\?}))
            raise "Invalid advisory pagination URL"
          end

          url = next_url
        end
        cache.dirname.mkpath
        cache.atomic_write(JSON.generate({ fetched_at: Time.now.utc.iso8601, dates: }))
        dates
      end

      private

      sig {
        params(repository: String, from: String, to: String, requests: Integer)
          .returns(T::Hash[String, T.any(String, Integer)])
      }
      def search_activity(repository, from, to, requests)
        {
          "pull_requests_opened" => ["pr", "created"],
          "issues_opened"        => ["issue", "created"],
        }.to_h do |metric, (type, date)|
          # Search has a separate limit: 30 requests/minute authenticated, 10 otherwise.
          sleep GitHub::API.credentials ? 2.1 : 6.1
          range_end = Date.iso8601(to) - 1
          query = "repo:#{repository} is:#{type} #{date}:#{from}..#{range_end}"
          result = GitHub::API.open_rest("https://api.github.com/search/issues?" \
                                         "q=#{URI.encode_www_form_component(query)}&per_page=1")
          raise "Incomplete GitHub search for #{repository}: #{metric}" if result.fetch("incomplete_results")

          [metric, Integer(result.fetch("total_count").to_s, 10)]
        end.merge("github_fetched_at" => Time.now.utc.iso8601, "github_queries" => requests + 2,
                  "github_method" => "search baseline")
      end

      sig { params(cache: Pathname, to: String).returns(T.nilable(T::Hash[String, T.any(String, Integer)])) }
      def cached_activity(cache, to)
        return unless cache.exist?

        cached = JSON.parse(cache.read)
        fetched_at = cached.fetch("github_fetched_at")
        return if fetched_at < to && !fetched_at.start_with?(Time.now.utc.strftime("%F"))

        cached.merge("github_queries" => 0)
      end
    end
  end
end
