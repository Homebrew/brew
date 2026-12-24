# typed: strict
# frozen_string_literal: true

module Utils
  module Analytics
    class Repository
      sig { returns(T::Array[T::Hash[String, T.nilable(T.any(String, Integer))]]) }
      def rows
        raise "Analytics require complete Git history for #{@name}" if git("rev-parse",
                                                                           "--is-shallow-repository") == "true"

        head = git("rev-parse", "HEAD")
        mailmap = git("ls-tree", "HEAD", "--", ".mailmap")
        cask_repository = @name == "Homebrew/homebrew-cask"
        formula_repository = ["Homebrew/homebrew-core", "Homebrew/legacy-homebrew"].include?(@name)
        release_repository = ["Homebrew/brew", "Homebrew/legacy-homebrew"].include?(@name)
        tags = if release_repository
          git("for-each-ref", "--merged=HEAD",
              "--format=%(refname:strip=2)%09%(*committerdate:unix)%09%(committerdate:unix)", "refs/tags")
        else
          ""
        end
        cache = HOMEBREW_CACHE/"analytics/git/#{@name}.json"
        data = cache.exist? ? JSON.parse(cache.read) : {}
        sources = HOMEBREW_LIBRARY_PATH.glob("utils/analytics/repository{.rb,/*.rb}")
        generator = Digest::SHA256.hexdigest(sources.map { |file| Digest::SHA256.file(file).hexdigest }.join)
        if data["head"] && data.values_at("mailmap", "generator") == [mailmap, generator]
          begin
            git("merge-base", "--is-ancestor", data.fetch("head"), "HEAD")
          rescue ErrorDuringExecution
            data = {}
          end
        else
          data = {}
        end
        year = Time.now.utc.year
        if data.values_at("head", "year", "tags") == [head, year, tags]
          @author_identities = data.fetch("authors")
          return data.fetch("rows")
        end

        authors = data.fetch("authors", {})
        range = data["head"] ? "#{data.fetch("head")}..HEAD" : "HEAD"
        git("log", "--no-merges", "--format=%ct%x09%aE", range).each_line do |line|
          timestamp, email = line.chomp.split("\t", 2)
          next if timestamp.nil? || email.nil?

          commit_year = timestamp_year(timestamp)
          # Historical author addresses can contain non-UTF-8 bytes.
          (authors[commit_year] ||= []) << email.unpack1("H*")
        end
        authors.transform_values!(&:uniq)
        @author_identities = authors
        first_years = authors.keys.sort.each_with_object({}) do |period, first|
          authors.fetch(period).each { |identity| first[identity] ||= period }
        end.values.tally

        pull_requests = merged_pull_requests(range, data.fetch("pull_requests", {}))
        merged_years = pull_requests.values.tally

        changes = data.fetch("changes", {})
        cask_changes(range, changes) if cask_repository

        revisions = data.fetch("year_end_revisions", {})
        missing_years = (2009...year).reject { |y| revisions.key?(y.to_s) }
        if missing_years.any?
          timeline = git("log", "--first-parent", "--format=%ct%x09%H", "HEAD").lines.map do |line|
            timestamp, revision = line.chomp.split("\t", 2)
            [timestamp.to_i, revision]
          end
          missing_years.each do |y|
            revisions[y.to_s] = timeline.find { |timestamp, _| timestamp < Time.utc(y + 1).to_i }&.last
          end
        end

        release_years = tags.lines.filter_map do |line|
          tag, annotated_date, commit_date = line.chomp.split("\t", -1)
          next unless tag&.match?(/\Av?\d+(?:\.\d+){1,2}\z/)

          timestamp_year(annotated_date.presence || commit_date)
        end.tally
        catalogues = data.fetch("catalogues", {})
        maintainers = data.fetch("maintainers", {})
        rows = ["current", *(2009..year).map(&:to_s).reverse].map do |period|
          current = period == "current"
          revision = if current || period == year.to_s
            head
          else
            revisions[period]
          end
          catalogue = if @name == "Homebrew/brew" || revision.nil?
            0
          else
            catalogues[revision] ||= catalogue_count(revision, formula_repository:)
          end
          if @name == "Homebrew/brew" && revision && !maintainers.key?(revision)
            readme = git("ls-tree", "--name-only", revision).lines(chomp: true).find do |file|
              file.match?(/\AREADME(?:\.md)?\z/)
            end
            identities = if readme
              git("show", "#{revision}:#{readme}").split(/\n\s*\n/).select do |paragraph|
                paragraph.match?(/\b(?:maintainers?|Project Leader|Technical Steering Committee)\b/i) &&
                  !paragraph.match?(/\bformer\b/i)
              end.join("\n").scan(%r{\]\(https?://github\.com/([\w-]+)/?\)}).flatten.map(&:downcase).uniq
            end
            maintainers[revision] = identities&.presence&.size
          end
          contributors = (current ? authors.values.flatten : authors.fetch(period, [])).uniq.size
          {
            "period"               => period,
            "revision"             => revision,
            "contributors"         => contributors,
            "new_contributors"     => current ? contributors : first_years.fetch(period, 0),
            "maintainers"          => maintainers[revision],
            "pull_requests_merged" => current ? pull_requests.size : merged_years.fetch(period, 0),
            "added"                => if cask_repository
                                        change_count(changes, period, "added")
            end,
            "removed"              => if cask_repository
                                        change_count(changes, period, "removed")
            end,
            "formulae"             => formula_repository ? catalogue : nil,
            "casks"                => cask_repository ? catalogue : nil,
            "releases"             => if release_repository
                                        if current
                                          release_years.values.sum
                                        else
                                          release_years.fetch(period, 0)
                                        end
            end,
          }
        end
        cache.dirname.mkpath
        cache.atomic_write(JSON.generate({ head:, year:, mailmap:, tags:, authors:, generator:,
                                           year_end_revisions: revisions, catalogues:, maintainers:, changes:,
                                           pull_requests:, rows: }))
        rows
      end
    end
  end
end
