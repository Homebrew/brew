# typed: strict
# frozen_string_literal: true

module Utils
  module Analytics
    class Repository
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
    end
  end
end
