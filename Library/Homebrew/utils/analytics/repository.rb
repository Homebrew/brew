# typed: strict
# frozen_string_literal: true

require "digest"

module Utils
  module Analytics
    # Repository analytics derived from local Git objects.
    class Repository
      # Inherited commits refer to legacy-homebrew PR numbers before these split commits.
      SPLIT_COMMITS = T.let({
        "Homebrew/brew"          => "c5132daf630",
        "Homebrew/homebrew-core" => "c491e31616b4",
      }.freeze, T::Hash[String, String])

      # Legacy issue #2326 (1 September 2010) is the first surviving numbered PR.
      FIRST_LEGACY_PULL_REQUEST = 2326

      # Mailmapped email identities by UTC year, hex-encoded for non-UTF-8 history.
      sig { returns(T::Hash[String, T::Array[String]]) }
      attr_reader :author_identities

      sig { params(path: Pathname, name: String).void }
      def initialize(path, name)
        @path = path
        @name = name
        @author_identities = T.let({}, T::Hash[String, T::Array[String]])
      end

      # Count current maintainers listed in a historical README.
      sig { params(revision: String).returns(T.nilable(Integer)) }
      def maintainer_count(revision)
        readme = git("ls-tree", "--name-only", revision).lines(chomp: true).find do |file|
          file.match?(/\AREADME(?:\.md)?\z/)
        end
        return unless readme

        git("show", "#{revision}:#{readme}").split(/\n\s*\n/).select do |paragraph|
          paragraph.match?(/\b(?:maintainers?|Project Leader|Technical Steering Committee)\b/i) &&
            !paragraph.match?(/\bformer\b/i)
        end.join("\n").scan(%r{\]\(https?://github\.com/([\w-]+)/?\)}).flatten.map(&:downcase).uniq.size.nonzero?
      end

      # Count package files in a historical tree without following aliases.
      sig { params(revision: String, formula_repository: T::Boolean).returns(Integer) }
      def catalogue_count(revision, formula_repository:)
        git("ls-tree", "-rz", revision).split("\0").count do |entry|
          metadata, path = entry.split("\t", 2)
          next false unless metadata&.match?(/\A100(?:644|755) blob /)

          if formula_repository
            path&.match?(%r{\A(?:Library/)?Formula/(?:[^/]+/)?[^/]+\.rb\z})
          else
            path&.match?(%r{\ACasks?/(?:[^/]+/)*[^/]+\.rb\z})
          end
        end
      end

      # Extract PR identities from merge subjects and closing references in this repository.
      sig { params(message: String).returns(T::Array[String]) }
      def pull_request_numbers(message)
        subject = message.lines.first.to_s.chomp
        numbers = [subject[/\AMerge pull request #(\d+)\b/, 1], subject[/\(#(\d+)\)\z/, 1]].compact
        numbers.concat(message.scan(/^Closes (.+?)\.?$/i).flatten.filter_map do |reference|
          reference[/\A#(\d+)\z/, 1] ||
            reference[/\A#{Regexp.escape(@name)}#(\d+)\z/i, 1] ||
            reference[%r{\Ahttps://github\.com/#{Regexp.escape(@name)}/pull/(\d+)\z}i, 1]
        end)
        numbers.reject! { |number| number.to_i < FIRST_LEGACY_PULL_REQUEST } if @name == "Homebrew/legacy-homebrew"
        numbers.uniq
      end

      sig { params(args: String).returns(String) }
      def git(*args)
        Utils.safe_popen_read("git", "-C", @path.to_s, args:).strip
      end

      sig { returns(T::Array[T::Hash[String, T.nilable(T.any(String, Integer))]]) }
      def rows
        raise "Analytics require complete Git history for #{@name}" if git("rev-parse",
                                                                           "--is-shallow-repository") == "true"

        head = git("rev-parse", "HEAD")
        mailmap = git("ls-tree", "HEAD", "--", ".mailmap")
        cask_repository = @name == "Homebrew/homebrew-cask"
        formula_repository = ["Homebrew/homebrew-core", "Homebrew/legacy-homebrew"].include?(@name)
        tags = release_tags
        cache = HOMEBREW_CACHE/"analytics/git/#{@name}.json"
        sources = HOMEBREW_LIBRARY_PATH.glob("utils/analytics/repository{.rb,/*.rb}")
        generator = Digest::SHA256.hexdigest(sources.map { |file| Digest::SHA256.file(file).hexdigest }.join)
        data = cache.exist? ? JSON.parse(cache.read) : {}
        data = {} unless cache_valid?(data, mailmap, generator)
        year = Time.now.utc.year
        if data.values_at("head", "year", "tags") == [head, year, tags]
          @author_identities = data.fetch("authors")
          return data.fetch("rows")
        end

        authors = data.fetch("authors", {})
        range = [data["head"], "HEAD"].compact.join("..")
        first_years = contributor_start_years(authors, range)

        pull_requests = merged_pull_requests(range, data.fetch("pull_requests", {}))
        merged_years = pull_requests.values.tally

        changes = data.fetch("changes", {})
        cask_changes(range, changes) if cask_repository

        revisions = data.fetch("year_end_revisions", {})
        fill_year_end_revisions(revisions, year)

        release_years = releases_by_year(tags)
        catalogues = data.fetch("catalogues", {})
        maintainers = data.fetch("maintainers", {})
        rows = ["current", *(2009..year).map(&:to_s).reverse].map do |period|
          # `revisions` only covers past years.
          revision = revisions.fetch(period, head)
          catalogue = revision_catalogue(catalogues, maintainers, revision, formula_repository:)
          if cask_repository
            added = change_count(changes, period, "added")
            removed = change_count(changes, period, "removed")
          end
          contributors = period_contributors(authors, period)
          {
            "period"               => period,
            "revision"             => revision,
            "contributors"         => contributors,
            "new_contributors"     => period_count(first_years, period),
            "maintainers"          => maintainers[revision],
            "pull_requests_merged" => period_count(merged_years, period),
            "added"                => added,
            "removed"              => removed,
            "formulae"             => formula_repository ? catalogue : nil,
            "casks"                => cask_repository ? catalogue : nil,
            "releases"             => (period_count(release_years, period) if release_repository?),
          }
        end
        cache.dirname.mkpath
        cache.atomic_write(JSON.generate({ head:, year:, mailmap:, tags:, authors:, generator:,
                                           year_end_revisions: revisions, catalogues:, maintainers:, changes:,
                                           pull_requests:, rows: }))
        rows
      end

      # Keep the first merge year for each pull request across incremental scans.
      sig { params(range: String, pull_requests: T::Hash[String, String]).returns(T::Hash[String, String]) }
      def merged_pull_requests(range, pull_requests)
        excluded = []
        if (split = SPLIT_COMMITS[@name]) &&
           system("git", "-C", @path.to_s, "cat-file", "-e", "#{split}^{commit}", out: File::NULL, err: File::NULL)
          excluded << "^#{split}^"
        end
        git("log", "--first-parent", "--reverse", "--format=%ct%x00%B%x00", range, *excluded)
          .split("\0")
          .each_slice(2) do |timestamp, message|
            next if message.nil?

            pull_request_numbers(message).each do |number|
              pull_requests[number] ||= timestamp_year(timestamp)
            end
          end
        pull_requests
      end

      # Count entries and exits from the cask catalogue, ignoring moves within it.
      sig {
        params(range: String, changes: T::Hash[String, T::Hash[String, Integer]])
          .returns(T::Hash[String, T::Hash[String, Integer]])
      }
      def cask_changes(range, changes)
        period = ""
        tokens = git("log", "--first-parent", "--reverse", "--raw", "--root", "--no-abbrev",
                     "--diff-merges=first-parent", "--find-renames=100%", "--format=%x00year%x00%ct",
                     "-z", range).split("\0")
        while (token = tokens.shift)
          if token == "year"
            period = timestamp_year(tokens.shift)
            next
          end
          next unless token.lstrip.start_with?(":")

          old_mode, new_mode, _, _, status = token.delete_prefix("\n").delete_prefix(":").split
          old_path = tokens.shift.to_s
          new_path = status&.start_with?("R") ? tokens.shift.to_s : old_path
          before = cask_entry?(old_mode, old_path)
          after = cask_entry?(new_mode, new_path)
          next if before == after

          metric = after ? "added" : "removed"
          period_changes = (changes[period] ||= {})
          period_changes[metric] = period_changes.fetch(metric, 0) + 1
        end
        changes
      end

      private

      sig {
        params(catalogues: T::Hash[String, Integer], maintainers: T::Hash[String, T.nilable(Integer)],
               revision: T.nilable(String), formula_repository: T::Boolean)
          .returns(Integer)
      }
      def revision_catalogue(catalogues, maintainers, revision, formula_repository:)
        catalogue = 0
        if @name == "Homebrew/brew"
          maintainers[revision] = maintainer_count(revision) if revision && !maintainers.key?(revision)
        elsif revision
          catalogue = catalogues[revision] ||= catalogue_count(revision, formula_repository:)
        end

        catalogue
      end

      sig { params(authors: T::Hash[String, T::Array[String]], period: String).returns(Integer) }
      def period_contributors(authors, period)
        return authors.values.flatten.uniq.size if period == "current"

        authors.fetch(period, []).uniq.size
      end

      sig { returns(T::Boolean) }
      def release_repository?
        ["Homebrew/brew", "Homebrew/legacy-homebrew"].include?(@name)
      end

      sig { returns(String) }
      def release_tags
        return "" unless release_repository?

        git("for-each-ref", "--merged=HEAD",
            "--format=%(refname:strip=2)%09%(*committerdate:unix)%09%(committerdate:unix)", "refs/tags")
      end

      sig { params(data: T::Hash[String, Object], mailmap: String, generator: String).returns(T::Boolean) }
      def cache_valid?(data, mailmap, generator)
        head = data["head"]
        return false unless head.is_a?(String)

        data.values_at("mailmap", "generator") == [mailmap, generator] && ancestor_of_head?(head)
      end

      sig { params(tags: String).returns(T::Hash[String, Integer]) }
      def releases_by_year(tags)
        tags.lines.filter_map do |line|
          tag, annotated_date, commit_date = line.chomp.split("\t", -1)
          next unless tag&.match?(/\Av?\d+(?:\.\d+){1,2}\z/)

          timestamp_year(annotated_date.presence || commit_date)
        end.tally
      end

      sig { params(revision: String).returns(T::Boolean) }
      def ancestor_of_head?(revision)
        git("merge-base", "--is-ancestor", revision, "HEAD")
        true
      rescue ErrorDuringExecution
        false
      end

      sig { params(mode: T.nilable(String), path: String).returns(T::Boolean) }
      def cask_entry?(mode, path)
        %w[100644 100755].include?(mode) && path.match?(%r{\ACasks?/(?:[^/]+/)*[^/]+\.rb\z})
      end

      sig { params(timestamp: T.nilable(String)).returns(String) }
      def timestamp_year(timestamp)
        Time.at(timestamp.to_i).utc.year.to_s
      end

      sig { params(counts: T::Hash[String, Integer], period: String).returns(Integer) }
      def period_count(counts, period)
        return counts.values.sum if period == "current"

        counts.fetch(period, 0)
      end

      sig { params(changes: T::Hash[String, T::Hash[String, Integer]], period: String, metric: String).returns(Integer) }
      def change_count(changes, period, metric)
        if period == "current"
          changes.values.sum { |counts| counts.fetch(metric, 0) }
        else
          changes.fetch(period, {}).fetch(metric, 0)
        end
      end

      sig { params(revisions: T::Hash[String, T.nilable(String)], year: Integer).void }
      def fill_year_end_revisions(revisions, year)
        missing_years = (2009...year).reject { |y| revisions.key?(y.to_s) }
        return if missing_years.empty?

        timeline = git("log", "--first-parent", "--format=%ct%x09%H", "HEAD").lines.map do |line|
          timestamp, revision = line.chomp.split("\t", 2)
          [timestamp.to_i, revision]
        end
        missing_years.each do |y|
          revisions[y.to_s] = timeline.find { |timestamp, _| timestamp < Time.utc(y + 1).to_i }&.last
        end
      end

      sig { params(authors: T::Hash[String, T::Array[String]], range: String).returns(T::Hash[String, Integer]) }
      def contributor_start_years(authors, range)
        git("log", "--no-merges", "--format=%ct%x09%aE", range).each_line do |line|
          timestamp, email = line.chomp.split("\t", 2)
          next if timestamp.nil? || email.nil?

          commit_year = timestamp_year(timestamp)
          # Historical author addresses can contain non-UTF-8 bytes.
          (authors[commit_year] ||= []) << email.unpack1("H*")
        end
        authors.transform_values!(&:uniq)
        @author_identities = authors
        authors.keys.sort.each_with_object({}) do |period, first|
          authors.fetch(period).each { |identity| first[identity] ||= period }
        end.values.tally
      end
    end
  end
end
