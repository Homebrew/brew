# typed: strict
# frozen_string_literal: true

module Utils
  module Analytics
    class FormulaHistory
      sig { params(state: Checkpoint, deadline: T.any(Float, Integer)).void }
      def seed(state, deadline)
        entries = if state.baseline.empty?
          []
        else
          git("ls-tree", "-rz", state.baseline).split("\0")
        end
        pending = entries.filter_map do |entry|
          metadata, path = entry.split("\t", 2)
          next if path.nil? || !formula_path?(path) || state.packages.key?(path)
          next unless metadata&.start_with?("100644 blob ", "100755 blob ")

          Change.new(path:, old_path: path, blob: metadata.split.fetch(2), regular: true)
        end
        pending.each_slice(BATCH_SIZE) do |changes|
          break if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

          sources = sources(changes.map(&:blob))
          changes.each { |change| apply(state, change, sources.fetch(change.blob), timestamp: 0) }
          save(state)
        end
        state.seeded = pending.all? { |change| state.packages.key?(change.path) }
        state.head = state.baseline if state.seeded
      end
      private :seed

      sig { returns(T::Array[[Symbol, Symbol]]) }
      def targets
        macos = MacOSVersion.new((HOMEBREW_MACOS_NEWEST_UNSUPPORTED.to_i - 1).to_s).to_sym
        [[macos, :arm], [macos, :intel], [:linux, :arm], [:linux, :intel]]
      end

      sig { params(range: String).returns(T::Array[Commit]) }
      def commits(range)
        tokens = git("log", "--first-parent", "--reverse", "--raw", "--root", "--no-abbrev",
                     "--diff-merges=first-parent", "--find-renames=50%", "--format=%x00commit%x00%H%x00%ct",
                     "-z", range).split("\0")
        commits = T.let([], T::Array[Commit])
        while (token = tokens.shift)
          if token == "commit"
            commits << Commit.new(revision: tokens.shift.to_s, timestamp: tokens.shift.to_i)
          elsif token.lstrip.start_with?(":")
            _, mode, _, blob, status = token.split
            path = tokens.shift.to_s
            new_path = status&.start_with?("R") ? tokens.shift.to_s : path
            next if !formula_path?(path) && !formula_path?(new_path)

            commits.fetch(-1).changes << Change.new(
              path: new_path, old_path: path, blob: blob.to_s,
              regular: %w[100644 100755].include?(mode) && formula_path?(new_path)
            )
          end
        end
        commits
      end

      # Fetch missing promisor objects together, avoiding one network fetch per old formula.
      sig { params(objects: T::Array[String]).returns(T::Hash[String, String]) }
      def sources(objects)
        missing = SystemCommand.run!(
          "git", args: ["-C", @path.to_s, "cat-file", "--batch-check"],
          input: objects.map { |object| "#{object}\n" }, env: { "GIT_NO_LAZY_FETCH" => "1" }
        ).stdout.lines.filter_map { |line| line.split.first if line.end_with?(" missing\n") }
        missing.each_slice(500) do |batch|
          Utils.safe_popen_write("git", "-C", @path.to_s, "-c", "fetch.negotiationAlgorithm=noop",
                                 "fetch", "--quiet", "--no-tags", "--no-write-fetch-head", "--filter=blob:none",
                                 "--stdin", "origin") { |pipe| pipe.puts(batch) }
        end
        result = T.let({}, T::Hash[String, String])
        Utils.safe_popen_write("git", "-C", @path.to_s, "cat-file", "--batch") do |pipe|
          objects.each do |object|
            pipe.puts(object)
            pipe.flush
            _, type, length = pipe.gets.to_s.split
            raise "Missing Git blob #{object}" if type != "blob"

            result[object] = pipe.read(Integer(length.to_s, 10)).to_s.force_encoding(Encoding::UTF_8)
            pipe.read(1)
          end
        end
        result
      end

      sig { params(path: String).returns(T::Boolean) }
      def formula_path?(path)
        path.match?(%r{\A(?:Library/)?Formula/(?:[^/]+/)?[^/]+\.rb\z})
      end
    end
  end
end
