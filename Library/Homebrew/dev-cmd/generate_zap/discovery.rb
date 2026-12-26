# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class GenerateZap
      sig { params(cask: Cask::Cask).returns(T::Array[String]) }
      def resolve_patterns_from_cask(cask)
        app_artifact = cask.artifacts.find { |a| a.is_a?(Cask::Artifact::App) }
        if app_artifact.is_a?(Cask::Artifact::App)
          return patterns_from_app_paths([app_artifact.target])
        end

        token_pattern = cask.token.tr("-", " ").split.map(&:capitalize).join(" ")
        pkgutil_receipt_patterns = T.let([], T::Array[String])
        cask.artifacts.each do |artifact|
          next unless artifact.is_a?(Cask::Artifact::AbstractUninstall)

          pkgutil = artifact.directives[:pkgutil]
          if pkgutil.is_a?(String)
            pkgutil_receipt_patterns << pkgutil
          elsif pkgutil.is_a?(Array)
            pkgutil.each { |pattern| pkgutil_receipt_patterns << pattern if pattern.is_a?(String) }
          end
        end

        pkg_app_paths = pkgutil_receipt_patterns.uniq.flat_map do |receipt_pattern|
          Cask::Pkg.all_matching(receipt_pattern, SystemCommand).flat_map do |pkg|
            pkg.pkgutil_bom_all.filter_map do |path|
              match = path.to_s.match(%r{\A(?<app_path>.*?\.app)(?:/|\z)}i)
              next if match.nil?

              Pathname.new(match[:app_path])
            end
          end
        end.uniq.select(&:directory?)

        unless pkg_app_paths.empty?
          ohai "No app artifact found in cask \"#{cask.token}\"; using installed package receipts."
          patterns = patterns_from_app_paths(pkg_app_paths)
          patterns << token_pattern unless patterns.any? { |pattern| pattern.casecmp?(token_pattern) }
          return patterns
        end

        ohai "No app artifact or installed package app found in cask \"#{cask.token}\"; using token as app name."
        [token_pattern]
      end

      sig { params(app_paths: T::Array[Pathname]).returns(T::Array[String]) }
      def patterns_from_app_paths(app_paths)
        app_paths.flat_map do |app_path|
          patterns = [app_path.basename(".app").to_s]
          info_plist = app_path/"Contents/Info.plist"
          next patterns if !info_plist.exist? || !info_plist.readable?

          plist = system_command!("plutil", args: ["-convert", "xml1", "-o", "-", info_plist]).plist
          bundle_identifier = plist["CFBundleIdentifier"]
          patterns << bundle_identifier if bundle_identifier.is_a?(String)
          patterns
        end.uniq
      end

      sig {
        params(
          directories:   T::Array[String],
          home_relative: T::Boolean,
          patterns:      T::Array[String],
        ).returns(T::Array[String])
      }
      def scan_directories(directories, home_relative:, patterns:)
        home = Dir.home
        downcased_patterns = patterns.map(&:downcase)
        matches = []

        directories.each do |dir|
          full_dir = home_relative ? File.join(home, dir) : dir
          next unless File.directory?(full_dir)

          each_readable_child(full_dir) do |entry|
            downcased_entry = entry.downcase
            next unless downcased_patterns.any? { |pattern| downcased_entry.include?(pattern) }

            full_path = File.join(full_dir, entry)
            matches << normalize_path(full_path)
          end
        end

        matches.uniq.sort
      end

      sig { params(patterns: T::Array[String]).returns(T::Array[String]) }
      def scan_home_root(patterns)
        home = Dir.home
        downcased_patterns = patterns.map(&:downcase)
        matches = []

        each_readable_child(home) do |entry|
          next unless entry.start_with?(".")

          downcased_entry = entry.downcase
          next unless downcased_patterns.any? { |pattern| downcased_entry.include?(pattern) }

          matches << normalize_path(File.join(home, entry))
        end

        matches.sort
      end

      sig { params(dir: String, block: T.proc.params(entry: String).void).void }
      def each_readable_child(dir, &block)
        Dir.each_child(dir, &block)
      rescue Errno::EPERM, Errno::EACCES
        # Skip directories we lack permission to read, e.g. macOS-protected paths.
        nil
      end
    end
  end
end
