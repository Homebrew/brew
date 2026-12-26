# typed: strict
# frozen_string_literal: true

module Utils
  module Analytics
    class PackageFeeds
      # Identifies package definitions in the repository's historical layout.
      sig { abstract.params(path: String).returns(T::Boolean) }
      def package_path?(path); end

      sig { params(offset: Integer).returns(T.nilable(T::Array[Change])) }
      def changes(offset)
        output = @history.git("log", @revision, "--first-parent", "--raw", "--root", "--no-abbrev",
                              "--diff-merges=first-parent", "--find-renames=50%",
                              "--max-count=#{BATCH_SIZE}", "--skip=#{offset}",
                              "--format=%x00commit%x00%H%x00%ct", "-z")
        return if output.empty?

        tokens = output.split("\0")
        result = T.let([], T::Array[Change])
        deleted = T.let({}, T::Hash[[String, String], [String, String]])
        commit = T.let("", String)
        timestamp = 0
        while (token = tokens.shift)
          if token == "commit"
            commit = tokens.shift || raise("Missing commit")
            timestamp = Integer(tokens.shift || raise("Missing commit date"), 10)
          elsif token.lstrip.start_with?(":")
            metadata = token.lstrip.delete_prefix(":").split
            old_mode = metadata.fetch(0)
            mode = metadata.fetch(1)
            before = metadata.fetch(2)
            after = metadata.fetch(3)
            status = metadata.fetch(4)
            old_path = tokens.shift || raise("Missing package path")
            path = if status.start_with?("R", "C")
              tokens.shift || raise("Missing renamed package path")
            else
              old_path
            end
            if status == "D" && %w[100644 100755].include?(old_mode) && package_path?(old_path)
              deleted[[commit, File.basename(old_path)]] = [old_path, before]
            end
            next if %w[100644 100755].exclude?(mode) || !package_path?(path)

            added = %w[100644 100755].exclude?(old_mode) || !package_path?(old_path)
            result << Change.new(commit:, timestamp:, path:, old_path:, before: added ? nil : before, after:, added:)
          end
        end
        result.each do |change|
          next unless change.added
          next unless (previous = deleted[[change.commit, File.basename(change.path)]])

          change.old_path, change.before = previous
          change.added = false
        end
        result
      end
    end
  end
end
