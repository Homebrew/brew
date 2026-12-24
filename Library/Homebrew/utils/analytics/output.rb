# typed: strict
# frozen_string_literal: true

module Utils
  module Analytics
    sig { params(args: Homebrew::Cmd::Info::Args, filter: T.nilable(String)).void }
    def self.output(args:, filter: nil)
      require "api"

      days = args.days || "30"
      category = args.category || "install"
      begin
        json = Homebrew::API::Analytics.fetch category, days
      rescue ArgumentError
        # Ignore failed API requests
        return
      end
      return if json.blank? || json["items"].blank?

      os_version = category == "os-version"
      cask_install = category == "cask-install"
      results = {}
      json["items"].each do |item|
        key = if os_version
          item["os_version"]
        elsif cask_install
          item["cask"]
        else
          item["formula"]
        end
        next if filter.present? && key != filter && !key.start_with?("#{filter} ")

        results[key] = item["count"].tr(",", "").to_i
      end

      if filter.present? && results.blank?
        onoe "No results matching `#{filter}` found!"
        return
      end

      table_output(category, days, results, os_version:, cask_install:)
    end

    sig { params(analytics: T::Hash[String, T.untyped], args: Homebrew::Cmd::Info::Args).void }
    def self.output_analytics(analytics, args:)
      full_analytics = args.analytics? || verbose?

      ohai "Analytics"
      analytics.each do |category, value|
        category = category.tr("_", "-")
        summaries = []

        value.each do |days, results|
          days = days.to_i
          if full_analytics
            next if args.days.present? && args.days&.to_i != days
            next if args.category.present? && args.category != category

            table_output(category, days.to_s, results)
          else
            total_count = results.values.sum
            summaries << "#{Formatter.number_readable(total_count)} (#{days} days)"
          end
        end

        puts "#{category}: #{summaries.join(", ")}" unless full_analytics
      end
    end

    # This flag is hidden because it is not intended for general use.
    # It relies on screen scraping some GitHub HTML that's not available as an API.
    # This seems very likely to break in the future.
    # That said, it's the only way to get the data we want right now.
    sig { params(formula: Formula, analytics: T::Hash[String, T.untyped], args: Homebrew::Cmd::Info::Args).void }
    def self.output_github_packages_downloads(formula, analytics, args:)
      return unless args.github_packages_downloads?
      return unless formula.core_formula?

      downloads = GitHubPackages.downloads(formula.name)
      unless downloads
        opoo "Failed to fetch GitHub Packages downloads for: #{formula.name}"
        return
      end

      puts "GitHub Packages downloads (since Bintray migration): #{format_count(downloads.all_time)}"
      puts "GitHub Packages downloads (30 days): #{format_count(downloads.last_30_days)}"
      puts "Download dates: #{downloads.start_date} to #{downloads.end_date}; fetched #{downloads.fetched_at}"

      install_count = analytics.dig("install", "30d")&.values&.sum
      return unless install_count&.positive?

      ratio = format("%.2f", downloads.last_30_days.to_f / install_count)
      puts "Downloads / analytics install events (30 days): #{ratio}x (#{format_count(install_count)} events)"
    end

    sig { params(formula: Formula, args: Homebrew::Cmd::Info::Args).void }
    def self.formula_output(formula, args:)
      return if Homebrew::EnvConfig.no_analytics? || Homebrew::EnvConfig.no_github_api?

      require "api"

      return unless Homebrew::API.formula_name? formula.name

      analytics = Homebrew::API::Analytics.formula_analytics formula.name
      return if analytics.blank?

      output_analytics(analytics, args:)
      output_github_packages_downloads(formula, analytics, args:)
    rescue ArgumentError
      # Ignore failed API requests
      nil
    end

    sig { params(cask: Cask::Cask, args: Homebrew::Cmd::Info::Args).void }
    def self.cask_output(cask, args:)
      return if Homebrew::EnvConfig.no_analytics? || Homebrew::EnvConfig.no_github_api?

      require "api"

      return unless Homebrew::API.cask_token?(cask.token)

      analytics = Homebrew::API::Analytics.cask_analytics cask.token
      return if analytics.blank?

      output_analytics(analytics, args:)
    rescue ArgumentError
      # Ignore failed API requests
      nil
    end
  end
end
