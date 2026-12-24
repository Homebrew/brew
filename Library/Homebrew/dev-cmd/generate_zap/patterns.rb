# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class GenerateZap
      sig { params(paths: T::Array[String]).returns(T::Array[String]) }
      def collapse_to_wildcards(paths)
        grouped = paths.group_by { |p| File.dirname(p) }

        result = []
        grouped.each_value do |entries|
          if entries.size == 1
            result << entries.first
            next
          end

          basenames = entries.map { |e| File.basename(e) }
          wildcarded = find_wildcard_groups(basenames)

          dir = File.dirname(entries.fetch(0))
          wildcarded.each do |name|
            result << File.join(dir, name)
          end
        end

        result.uniq.sort
      end

      sig { params(paths: T::Array[String]).returns(T::Array[String]) }
      def replace_uuids(paths)
        paths.map { |p| p.gsub(UUID_PATTERN, "*") }.uniq.sort
      end

      sig { params(paths: T::Array[String]).returns(T::Array[String]) }
      def glob_shared_filelists(paths)
        paths.map { |p| p.sub(SHARED_FILELIST_PATTERN, ".sfl*") }.uniq.sort
      end

      sig { params(paths: T::Array[String]).returns(T::Array[String]) }
      def derive_rmdir_candidates(paths)
        home = Dir.home
        candidates = []

        paths.each do |path|
          expanded = if path.start_with?("~")
            File.join(home, path[2..])
          else
            path
          end
          parent = File.dirname(expanded)

          next unless parent.match?(%r{/(Application Support|Containers|Group Containers)/})

          normalized = normalize_path(parent)

          next if RMDIR_EXCLUSIONS.any? { |excl| normalized == "~/#{excl}" || normalized == excl }

          candidates << normalized unless paths.include?(normalized)
        end

        candidates.uniq.sort
      end

      sig { params(path: String).returns(String) }
      def normalize_path(path)
        home = Dir.home
        path.start_with?(home) ? path.sub(home, "~") : path
      end

      private

      sig { params(basenames: T::Array[String]).returns(T::Array[String]) }
      def find_wildcard_groups(basenames)
        return basenames if basenames.size <= 1

        used = Array.new(basenames.size, false)
        result = []

        basenames.each_with_index do |name, i|
          next if used[i]

          group_indices = [i]
          basenames.each_with_index do |other, j|
            next if i == j || used[j]
            next unless other.start_with?(name)

            group_indices << j
          end

          if group_indices.size > 1
            result << "#{name}*"
            group_indices.each { |idx| used[idx] = true }
          else
            result << name
          end
        end

        result
      end
    end
  end
end
