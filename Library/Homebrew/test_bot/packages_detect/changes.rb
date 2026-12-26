# typed: strict
# frozen_string_literal: true

module Homebrew
  module TestBot
    class PackagesDetect
      # Returns the added, modified and deleted package names in a Git revision range.
      sig {
        params(tap: Tap, revisions: String, check_cask_paths: T::Boolean)
          .returns(T::Hash[Symbol, [T::Array[String], T::Array[String], T::Array[String]]])
      }
      def self.changed_packages(tap, revisions, check_cask_paths: false)
        changes = Utils.safe_popen_read(
          Utils::Git.git, "-C", tap.path, "diff", "--no-renames", "--name-status", "-z", "--diff-filter=AMD",
          revisions, "--", "*.rb"
        )
        packages = T.let({ formula: {}, cask: {} }, T::Hash[Symbol, T::Hash[String, T::Array[String]]])
        misplaced = []
        changes.split("\0").each_slice(2) do |entry|
          status = entry.fetch(0)
          file = entry.fetch(1)
          # `GITHUB_OUTPUT` and workflow commands are line-based.
          raise "Invalid file name: #{file.inspect}" if file.match?(/[[:cntrl:]]/)

          if tap.cask_file?(file)
            by_status = packages.fetch(:cask)
          elsif check_cask_paths && status != "D" && !file.start_with?("cmd/", ".github/actions/")
            misplaced << file
            next
          elsif tap.formula_file?(file)
            by_status = packages.fetch(:formula)
          else
            next
          end

          name = tap.formula_file_to_name(Pathname(file))
          # Package lists in `GITHUB_OUTPUT` are comma-separated.
          raise "Invalid package name: #{name.inspect}" if status != "D" && name.include?(",")

          (by_status[status] ||= []) << name
        end

        if misplaced.any?
          misplaced.each do |file|
            puts "::error file=#{GitHub::Actions.escape_property(file)}::File is in wrong directory."
          end
          raise "Found Ruby files in wrong directory:\n#{misplaced.join("\n")}"
        end

        # Moving a package between subdirectories changes its path but keeps its name.
        packages.transform_values do |by_status|
          added = by_status.fetch("A", [])
          deleted = by_status.fetch("D", [])
          [added - deleted, by_status.fetch("M", []) | (added & deleted), deleted - added]
        end
      end

      private

      sig { params(ref: String).returns(String) }
      def rev_parse(ref)
        Utils.popen_read(git, "-C", repository, "rev-parse", "--verify", "--quiet", ref).strip
      end

      sig { returns(String) }
      def current_sha1
        rev_parse("HEAD")
      end
    end
  end
end
