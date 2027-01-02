# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Contributions
      sig { returns([String, String]) }
      def report_dates
        maintainer_report_csv = args.maintainer_report_csv
        if maintainer_report_csv && !args.from && !args.to
          unless maintainer_report_csv.to_s.match?(/\A\d{4}-[1-4]\z/)
            odie "`--maintainer-report-csv` requires YEAR-QUARTER or both `--from` and `--to`."
          end
          quarter_parts = maintainer_report_csv.to_s.split("-")
          from, to = reporting_quarter_dates(quarter_parts.fetch(1).to_i, quarter_parts.fetch(0).to_i)
        else
          if maintainer_report_csv
            if args.from.nil? || args.to.nil?
              odie "`--maintainer-report-csv` requires both `--from` and `--to`."
            end
            if maintainer_report_csv.is_a?(String)
              odie "Use `--maintainer-report-csv` without a value with `--from` and `--to`."
            end
          end
          from, to = date_range
        end
        if maintainer_report_csv
          from = Date.iso8601(from).iso8601
          to = Date.iso8601(to).iso8601
          odie "`--from` must precede `--to`." if from >= to
          $stderr.puts "Maintainer report dates: #{from}-to-#{to}"
        elsif args.verbose?
          puts "Date range is #{time_period(from:, to:)}."
        end

        [from, to]
      end

      sig { params(username: String, grand_total: T::Hash[Symbol, Integer], from: String, to: String).void }
      def print_contributions(username, grand_total, from:, to:)
        hit_cap = grand_total.fetch(:merged_pr_author_hit_cap, 0)
        greater_than_total = T.let(hit_cap.positive?, T::Boolean)
        contributions = CONTRIBUTION_TYPES.keys.filter_map do |type|
          type_count = grand_total[type]
          next if type_count.nil? || type_count.zero?

          count_prefix = ""
          if ([:merged_pr_author, :merged_pr].include?(type) && hit_cap.positive?) ||
             (type == :approved_pr_review && type_count >= MAX_PR_SEARCH) || type_count >= MAX_CONTRIBUTIONS
            greater_than_total ||= true
            count_prefix = ">="
          end

          pretty_type = CONTRIBUTION_TYPES.fetch(type)
          times = Utils.pluralize("time", type_count, include_count: true)
          "#{count_prefix}#{times} (#{pretty_type})"
        end
        qualifying_total = contribution_count(grand_total.slice(*QUALIFYING_CONTRIBUTION_TYPES))
        total = Utils.pluralize("time", qualifying_total, include_count: true)
        total_prefix = ">=" if greater_than_total
        contributions << "#{total_prefix}#{total} (total)"

        contributions_string = [
          "#{username} contributed",
          Utils::Text.to_sentence(contributions),
          "#{time_period(from:, to:)}.",
        ].join(" ")
        (args.csv? ? $stderr : $stdout).puts contributions_string
      end

      private

      sig { returns([String, String]) }
      def date_range
        quarter = args.quarter.presence.to_i
        odie "Value for `--quarter` must be between 1 and 4." if args.quarter.present? && !quarter.between?(1, 4)
        quarter_dates = reporting_quarter_dates(quarter) unless quarter.zero?
        from = args.from.presence || quarter_dates&.first || Date.today.prev_year.iso8601
        to = args.to.presence || quarter_dates&.last || (Date.today + 1).iso8601
        [from, to]
      end
    end
  end
end
