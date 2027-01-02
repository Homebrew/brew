# typed: strict
# frozen_string_literal: true

module Utils
  module Analytics
    class API
      sig { params(name: String).returns(T::Hash[String, T.anything]) }
      def archived_report(name)
        history = @history
        return {} unless history

        report = JSON.parse(Pathname(history).read).fetch(name, {})
        unless (0...Time.now.utc.year).cover?(report.fetch("through_year", 0))
          raise UsageError, "Historical aggregates must exclude the current and future years"
        end

        report
      end

      sig { params(row: T.anything, archived: T::Hash[String, T.anything]).returns(T::Boolean) }
      def historical_row?(row, archived)
        case row
        when Hash
          period = row.fetch("period") { row.fetch("date")[0, 4] }
          !(period == "current" || period.to_i > archived.fetch("through_year", 0))
        else false
        end
      end

      sig { params(repositories: T::Hash[String, Pathname]).void }
      def generate_repositories(repositories: {
        "Homebrew/brew"          => HOMEBREW_REPOSITORY,
        "Homebrew/homebrew-core" => CoreTap.instance.path,
        "Homebrew/homebrew-cask" => CoreCaskTap.instance.path,
      })
        if (legacy = @legacy_homebrew)
          repositories = repositories.merge("Homebrew/legacy-homebrew" => Pathname(legacy).expand_path)
        end
        git_repositories = repositories.to_h do |name, path|
          [name, Utils::Analytics::Repository.new(path, name)]
        end
        today = Time.now.utc.to_date
        archived = archived_report("github")
        disclosures = blog_posts.reject { |post| post.key?("version") }
        data = {
          generated_at: Time.now.utc.iso8601,
          start_year:   2009,
          repositories: git_repositories.to_h do |repo, repository|
            rows = repository_rows(repo, repository, archived, disclosures, today)
            [repo, { source: "https://github.com/#{repo}", rows: }]
          end,
        }
        data[:security_disclosures] = disclosures
        data[:maintainer_history] = archived["maintainer_history"] if archived["maintainer_history"]
        combined = git_repositories.slice("Homebrew/brew", "Homebrew/homebrew-core", "Homebrew/homebrew-cask")
        first_years = first_year_counts(combined)
        data[:combined_contributors] = {
          repositories: combined.keys,
          rows:         ["current", *(2009..today.year).to_a.reverse.map(&:to_s)].map do |period|
            identities = combined.values.flat_map do |repository|
              if period == "current"
                repository.author_identities.values.flatten
              else
                repository.author_identities.fetch(period, [])
              end
            end
            new_contributors = if period == "current"
              identities.uniq.size
            else
              first_years.fetch(period, 0)
            end
            { period:, contributors: identities.uniq.size,
              new_contributors: new_contributors }
          end,
        }
        preserve_archived_contributors(archived, data[:combined_contributors][:rows])
        Utils::Analytics.write_api("github", "history", data)
      end

      private

      sig { params(archived: T::Hash[String, T.anything], rows: T::Array[T::Hash[Symbol, T.any(String, Integer)]]).void }
      def preserve_archived_contributors(archived, rows)
        case saved = archived["combined_contributors"]
        when Hash
          rows.map! do |row|
            next row unless historical_row?({ "period" => row[:period] }, archived)

            saved.fetch("rows").find { |entry| entry.fetch("period") == row[:period] } || row
          end
        end
      end

      sig { params(combined: T::Hash[String, Utils::Analytics::Repository]).returns(T::Hash[String, Integer]) }
      def first_year_counts(combined)
        combined.values
                .flat_map { |repository| repository.author_identities.keys }
                .uniq
                .sort
                .each_with_object({}) do |period, first|
          combined.each_value do |repository|
            repository.author_identities.fetch(period, []).each { |identity| first[identity] ||= period }
          end
        end.values
           .tally
      end

      sig {
        params(repo: String, repository: Repository, archived: T::Hash[String, T.anything],
               disclosures: T::Array[T::Hash[String, String]], today: Date)
          .returns(T::Array[T::Hash[String, T.nilable(T.any(String, Integer))]])
      }
      def repository_rows(repo, repository, archived, disclosures, today)
        puts "Generating repository analytics for #{repo}"
        historical_rows = case saved_repositories = archived["repositories"]
        when Hash
          Array(saved_repositories.dig(repo, "rows")).select { |row| historical_row?(row, archived) }
        else []
        end
        legacy = repo == "Homebrew/legacy-homebrew" && historical_rows.any?
        advisories = legacy ? [] : repository_advisories(repo)
        rows = repository.rows.map do |row|
          period = row.fetch("period").to_s
          next row if period == "current"
          if (saved = historical_rows.find { |entry| entry.fetch("period") == period })
            next saved
          end

          from = "#{period}-01-01"
          to = "#{period.to_i.succ}-01-01"
          to = today.iso8601 if period == today.year.to_s
          activity = if legacy
            { "pull_requests_opened" => 0, "issues_opened" => 0 }
          else
            github_activity(repo, from:, to:).except("pull_requests_merged")
          end
          period_dates = from...to
          activity.merge(
            row, "security_advisories" => advisories.count { |date| period_dates.cover?(date) },
            "security_disclosures" => disclosures.count do |post|
              repo == "Homebrew/brew" && period_dates.cover?(post.fetch("date"))
            end,
            "start_date" => from, "end_date" => to
          )
        end
        update_current_period(today, rows)
        rows
      end

      sig { params(today: Date, rows: T::Array[T::Hash[String, T.nilable(T.any(String, Integer))]]).void }
      def update_current_period(today, rows)
        current_rows, yearly_rows = rows.partition { |row| row["period"] == "current" }
        if (current = current_rows.first)
          cumulative_metrics = %w[pull_requests_opened pull_requests_merged issues_opened security_advisories
                                  security_disclosures]
          cumulative_metrics.each do |metric|
            current[metric] = yearly_rows.sum { |row| row.fetch(metric, 0).to_i }
          end
          current["start_date"] = "2009-01-01"
          current["end_date"] = today.iso8601
        end
      end
    end
  end
end
