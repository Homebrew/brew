# typed: strict
# frozen_string_literal: true

module Utils
  module Analytics
    class API
      sig { returns(T::Array[T::Hash[String, String]]) }
      def blog_posts
        path = @homebrew_site
        return [] unless path

        Utils.safe_popen_read("git", "-C", path, "ls-tree", "-r", "--name-only", "HEAD", "--", "_posts")
             .lines(chomp: true)
             .filter_map do |file|
          match = file.match(
            %r{\A_posts/(\d{4})-(\d{2})-(\d{2})-(homebrew-\d+\.\d+\.\d+|security-incident-disclosure)\.md\z},
          )
          next unless match

          post = { "date" => match.captures.first(3).join("-"),
                   "url"  => "https://brew.sh/#{match.captures.join("/")}/" }
          post["version"] = match[4].to_s.delete_prefix("homebrew-") if match[4].to_s.start_with?("homebrew-")
          post
        end
      end

      sig { void }
      def generate_releases
        data = Utils::Analytics::Releases.new(HOMEBREW_REPOSITORY).report
        if @history
          archived = archived_report("releases")
          %w[releases aggregates years].each do |key|
            data[key] = Array(data[key]).reject do |row|
              historical_row?(row, archived)
            end + Array(archived.fetch(key, [])).select { |row| historical_row?(row, archived) }
          end
        end
        announcements = blog_posts.filter_map do |post|
          [post.fetch("version"), post.fetch("url")] if post.key?("version")
        end.to_h
        %w[releases aggregates].each do |key|
          Array(data[key]).each do |row|
            case row
            when Hash
              row["blog_url"] = announcements[row.fetch("version")] if announcements.key?(row.fetch("version"))
            end
          end
        end
        Utils::Analytics.write_api("releases", "history", data)
      end

      sig { void }
      def generate_formula_history
        archived = archived_report("formula-history")
        data = Utils::Analytics::FormulaHistory.new(CoreTap.instance.path).report(
          start_year: case start_year = archived["start_year"]
          when Integer then start_year
          end,
        )
        catalogues = Utils::Analytics::Repository.new(CoreTap.instance.path, "Homebrew/homebrew-core").rows
        case rows = data.fetch("rows")
        when Array
          rows.each do |row|
            next unless row.is_a?(Hash)

            row["formulae"] = if data["complete"]
              catalogues.find { |catalogue| catalogue["period"] == row["period"] }&.fetch("formulae")
            end
          end
        else
          raise "Invalid formula history rows"
        end
        if @history
          data["rows"] = Array(data["rows"]).reject do |row|
            historical_row?(row, archived)
          end + Array(archived.fetch("rows", [])).select { |row| historical_row?(row, archived) }
        end
        update_current_history(archived, data)
      end

      private

      sig { params(archived: T::Hash[String, T.anything], data: T::Hash[String, T.anything]).void }
      def update_current_history(archived, data)
        case rows = data["rows"]
        when Array
          if (current = rows.find { |row| row.fetch("period") == "current" })
            Utils::Analytics::FormulaHistory::METRICS.each do |metric|
              values = rows.reject { |row| row.fetch("period") == "current" }.map { |row| row[metric] }
              current[metric] = values.sum if values.all?(Integer)
            end
          end
        end
        data["historical_backfill"] = archived["historical_backfill"] if archived["historical_backfill"]
        Utils::Analytics.write_api("formula-history", "history", data)
      end
    end
  end
end
