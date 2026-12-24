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
        message.scan(/^Closes (.+?)\.?$/i).flatten.each do |reference|
          number = reference[/\A#(\d+)\z/, 1] ||
                   reference[/\A#{Regexp.escape(@name)}#(\d+)\z/i, 1] ||
                   reference[%r{\Ahttps://github\.com/#{Regexp.escape(@name)}/pull/(\d+)\z}i, 1]
          numbers << number if number
        end
        if @name == "Homebrew/legacy-homebrew"
          numbers.reject! { |number| number.to_i < FIRST_LEGACY_PULL_REQUEST }
        end
        numbers.uniq
      end

      sig { params(mode: T.nilable(String), path: String).returns(T::Boolean) }
      def cask_entry?(mode, path)
        %w[100644 100755].include?(mode) && path.match?(%r{\ACasks?/(?:[^/]+/)*[^/]+\.rb\z})
      end
      private :cask_entry?

      sig { params(timestamp: T.nilable(String)).returns(String) }
      def timestamp_year(timestamp)
        Time.at(timestamp.to_i).utc.year.to_s
      end
      private :timestamp_year

      sig { params(changes: T::Hash[String, T::Hash[String, Integer]], period: String, metric: String).returns(Integer) }
      def change_count(changes, period, metric)
        if period == "current"
          changes.values.sum { |counts| counts.fetch(metric, 0) }
        else
          changes.fetch(period, {}).fetch(metric, 0)
        end
      end
      private :change_count

      sig { params(args: String).returns(String) }
      def git(*args)
        Utils.safe_popen_read("git", "-C", @path.to_s, args:).strip
      end
    end

    require_relative "repository/rows"
    require_relative "repository/history"
  end
end
