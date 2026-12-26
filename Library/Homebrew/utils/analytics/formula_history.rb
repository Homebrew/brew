# typed: strict
# frozen_string_literal: true

require "api"
require "digest"
require "formula_versions"
require "vulns/platform_independence"

module Utils
  module Analytics
    # Incremental stable-version history on core's first-parent branch.
    class FormulaHistory
      class Build < T::Struct
        const :version, T.nilable(String)
        const :revision, Integer, default: 0
        const :rebuild, Integer, default: 0
        const :error, T.nilable(String)
      end

      class Package < T::Struct
        prop :blob, String
        prop :builds, T::Hash[String, Build]
        prop :versions, T::Array[String], default: []
        prop :updated_at, Integer, default: 0
        prop :unknown_at, Integer, default: 0
      end

      class Checkpoint < T::Struct
        const :signature, String
        const :start_year, Integer
        const :baseline, String
        prop :seeded, T::Boolean, default: false
        prop :head, String, default: ""
        prop :packages, T::Hash[String, Package], default: {}
        prop :years, T::Hash[String, T::Hash[String, Integer]], default: {}
      end

      class Change < T::Struct
        const :path, String
        const :old_path, String
        const :blob, String
        const :regular, T::Boolean
      end

      class Commit < T::Struct
        const :revision, String
        const :timestamp, Integer
        const :changes, T::Array[Change], default: []
      end

      METRICS = %w[added removed versions major minor patch other revision_bumps bottle_rebuilds unreadable].freeze
      VERSION_PARTS = %w[major minor patch].freeze
      BATCH_SIZE = 100
      MAX_RUN_SECONDS = 600

      sig { params(path: Pathname, cache: Pathname).void }
      def initialize(path, cache: HOMEBREW_CACHE/"analytics/git/formula-history.json")
        @path = path
        @cache = cache
      end

      # A cold backfill may span runs; only complete reports describe today's catalogue.
      sig { params(start_year: T.nilable(Integer), max_seconds: Integer).returns(T::Hash[String, T.anything]) }
      def report(start_year: nil, max_seconds: MAX_RUN_SECONDS)
        if git("rev-parse", "--is-shallow-repository") == "true"
          raise "Formula history requires a complete Git history"
        end

        target = git("rev-parse", "HEAD")
        saved = JSON.parse(@cache.read) if @cache.exist?
        start_year ||= saved&.fetch("start_year", nil) || (Time.now.utc.year - 5)
        generator_files = %w[utils/analytics/formula_history formula_versions version resource software_spec
                             vulns/platform_independence].flat_map do |name|
          HOMEBREW_LIBRARY_PATH.glob("#{name}{.rb,/*.rb}")
        end
        signature = Digest::SHA256.hexdigest(
          generator_files.map { |file| Digest::SHA256.file(file).hexdigest }.join + targets.to_s + start_year.to_s,
        )
        if saved && saved["signature"] == signature
          # Sorbet's nested deserialiser resolves Utils against T::Props::Utils.
          saved.fetch("packages").transform_values! do |package|
            package.fetch("builds").transform_values! { |build| Build.from_hash(build) }
            Package.new(**package.transform_keys(&:to_sym))
          end
          state = Checkpoint.new(**saved.transform_keys(&:to_sym))
          begin
            git("merge-base", "--is-ancestor", state.head.presence || state.baseline.presence || target, target)
          rescue ErrorDuringExecution
            state = nil
          end
        end
        state ||= Checkpoint.new(signature:, start_year:, baseline: git(
          "rev-list", "--first-parent", "-1", "--before=#{start_year}-01-01T00:00:00Z", target
        ))
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + max_seconds
        Homebrew::API.with_no_api_env do
          seed(state, deadline) unless state.seeded
          if state.seeded && state.head != target
            range = state.head.empty? ? target : "#{state.head}..#{target}"
            git("rev-list", "--first-parent", "--reverse",
                range).lines(chomp: true).each_slice(BATCH_SIZE) do |revisions|
              break if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

              batch = commits(state.head.empty? ? revisions.fetch(-1) : "#{state.head}..#{revisions.fetch(-1)}")
              sources = sources(batch.flat_map(&:changes).select(&:regular).map(&:blob).uniq)
              batch.each do |commit|
                commit.changes.each do |change|
                  apply(state, change, sources[change.blob], timestamp: commit.timestamp)
                end
                state.head = commit.revision
              end
              save(state)
            end
          end
        end
        save(state)
        complete = state.seeded && state.head == target
        cutoff_date = Time.now.utc.to_date << 12
        cutoff = Time.utc(cutoff_date.year, cutoff_date.month, cutoff_date.day).to_i
        processed_date = git("show", "-s", "--format=%cI", state.head) unless state.head.empty?
        {
          "generated_at"           => Time.now.utc.iso8601,
          "source"                 => "https://github.com/Homebrew/homebrew-core",
          "start_year"             => state.start_year,
          "revision"               => state.head.presence,
          "target_revision"        => target,
          "complete"               => complete,
          "processed_through"      => processed_date,
          "platforms"              => targets.map { |os, arch| "#{os}/#{arch}" },
          "maintenance"            => if complete
                                        state.packages.values.map do |package|
                                          if package.updated_at >= cutoff
                                            "updated"
                                          elsif package.unknown_at >= cutoff || package.builds.values.any?(&:error)
                                            "unknown"
                                          elsif package.builds.values.all? { |build| build.version.nil? }
                                            "no_stable_version"
                                          else
                                            "unchanged"
                                          end
                                        end.tally
          end,
          "maintenance_start_date" => Time.at(cutoff).utc.to_date.iso8601,
          "rows"                   => ["current", *Time.now.utc.year.downto(state.start_year)].map do |period|
            period = period.to_s
            METRICS.to_h do |metric|
              count = if period == "current"
                state.years.values.sum { |counts| counts.fetch(metric, 0) }
              else
                state.years.fetch(period, {}).fetch(metric, 0)
              end
              if !complete && (processed_date.nil? || (period != "current" && period.to_i > processed_date.to_i))
                count = nil
              end
              [metric, count]
            end.merge("period" => period)
          end,
        }
      end

      sig { params(state: Checkpoint).void }
      def save(state)
        @cache.dirname.mkpath
        @cache.atomic_write(JSON.generate(state.serialize))
      end

      sig { params(args: String).returns(String) }
      def git(*args)
        Utils.safe_popen_read("git", "-C", @path.to_s, args:).strip
      end
    end

    require_relative "formula_history/changes"
    require_relative "formula_history/revisions"
  end
end
