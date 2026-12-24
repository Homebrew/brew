# typed: strict
# frozen_string_literal: true

require "utils/analytics/formula_history"

module Utils
  module Analytics
    # Collects and writes bounded package feeds from first-parent Git history.
    class PackageFeeds
      extend T::Helpers

      abstract!

      class Change < T::Struct
        const :commit, String
        const :timestamp, Integer
        const :path, String
        const :after, String
        prop :old_path, String
        prop :before, T.nilable(String)
        prop :added, T::Boolean
      end

      Entry = T.type_alias { T::Hash[String, T.any(String, T::Array[String])] }
      Builds = T.type_alias { T::Hash[String, FormulaHistory::Build] }
      LIMITS = T.let({ "new" => 50, "updated" => 500 }.freeze, T::Hash[String, Integer])
      BATCH_SIZE = 100

      # Atomically writes the generated feeds.
      sig { params(repository: Pathname, output: Pathname, kind: String).void }
      def self.write(repository:, output:, kind:)
        feeds = new(repository).generate
        output.dirname.mkpath
        output.atomic_write("#{JSON.pretty_generate(feeds)}\n")
        puts "Generated #{feeds.fetch("new").length} new and #{feeds.fetch("updated").length} updated #{kind} entries"
      end

      sig { params(repository: Pathname).void }
      def initialize(repository)
        @history = T.let(FormulaHistory.new(repository), FormulaHistory)
        revision = @history.git("rev-parse", "--verify", "refs/remotes/origin/HEAD^{commit}")
        @revision = T.let(revision, String)
        @builds = T.let({}, T::Hash[[String, String], Builds])
      end

      sig { returns(T::Hash[String, T.any(String, T::Array[Entry])]) }
      def generate
        if @history.git("rev-parse", "--is-shallow-repository") == "true"
          raise "Package feeds require complete Git history; unshallow the tap checkout first"
        end

        feeds = LIMITS.to_h { |name, _limit| [name, T.let([], T::Array[Entry])] }
        offset = 0
        until feeds.all? { |name, entries| entries.length >= LIMITS.fetch(name) }
          changes = changes(offset)
          break if changes.nil?

          selected = changes.select do |change|
            feed = change.added ? "new" : "updated"
            feeds.fetch(feed).length < LIMITS.fetch(feed)
          end
          blobs = selected.flat_map { |change| [change.before, change.after] }.compact.uniq
          sources = blobs.empty? ? {} : @history.sources(blobs)
          selected.each do |change|
            feed = change.added ? "new" : "updated"
            next if feeds.fetch(feed).length >= LIMITS.fetch(feed)

            after = builds(change.path, change.after, sources)
            before_blob = change.before
            before = (builds(change.old_path, before_blob, sources) if before_blob)
            next if before && after.none? do |platform, build|
              old = before.fetch(platform)
              build.version && (old.version != build.version || build.revision > old.revision)
            end

            feeds.fetch(feed) << {
              "id"       => "#{change.commit}:#{change.path}",
              "name"     => File.basename(change.path, ".rb"),
              "date"     => Time.at(change.timestamp).utc.iso8601,
              "commit"   => change.commit,
              "versions" => after.values.filter_map do |build|
                next unless (version = build.version)

                build.revision.positive? ? "#{version}_#{build.revision}" : version
              end.uniq,
            }
          end
          offset += BATCH_SIZE
        end
        { "revision" => @revision, **feeds }
      end

      sig { params(path: String, blob: String, sources: T::Hash[String, String]).returns(Builds) }
      def builds(path, blob, sources)
        @builds[[path, blob]] ||= read_builds(path, blob, sources.fetch(blob))
      end

      # Reads platform-specific versions from a package definition.
      sig { abstract.params(path: String, blob: String, source: String).returns(Builds) }
      def read_builds(path, blob, source); end
    end

    require_relative "package_feeds/changes"
  end
end
