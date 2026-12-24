# typed: strict
# frozen_string_literal: true

module Utils
  module Analytics
    class FormulaHistory
      sig { params(path: String, source: String).returns(T::Hash[String, Build]) }
      def builds(path, source)
        independent = Homebrew::Vulns::PlatformIndependence.source?(source)
        result = T.let({}, T::Hash[String, Build])
        targets.each do |os, arch|
          result["#{os}/#{arch}"] = if independent && (shared = result.values.first)
            shared
          else
            Homebrew::SimulateSystem.with(os:, arch:) do
              versions = FormulaVersions.new(@path/path, repository: @path, simulated_target: true)
              versions.formula_at_revision(Digest::SHA256.hexdigest(source), path, source:) do |formula|
                Build.new(version: formula.stable&.version&.to_s, revision: formula.revision,
                          rebuild: formula.stable&.bottle_specification&.rebuild || 0)
              end || Build.new(version: nil, error: versions.load_error&.class&.name || "Unavailable formula")
            ensure
              Formulary.clear_cache
            end
          end
        end
        result
      end

      sig { params(state: Checkpoint, change: Change, source: T.nilable(String), timestamp: Integer).void }
      def apply(state, change, source, timestamp:)
        previous = state.packages.delete(change.old_path)
        counts = state.years[Time.at(timestamp).utc.year.to_s] ||= {} if timestamp.positive?
        unless change.regular
          counts["removed"] = counts.fetch("removed", 0) + 1 if counts && previous
          return
        end
        current = if previous && previous.blob == change.blob
          previous.builds
        else
          builds(change.path, source || raise("Missing Git blob #{change.blob}"))
        end
        package = previous || Package.new(blob: change.blob, builds: {})
        observed = current.values.filter_map(&:version).uniq
        events = T.let([], T::Array[String])
        events << "added" unless previous
        changed = current.filter_map do |platform, build|
          old = package.builds[platform]
          next if old.nil?

          old_version = old.version
          version = build.version
          next if old_version.nil? || version.nil?

          if old_version != version
            before = Version.new(old_version)
            after = Version.new(version)
            if after > before
              VERSION_PARTS.find { |part| before.public_send(part) != after.public_send(part) } || "other"
            else
              "other"
            end
          elsif build.revision > old.revision
            "revision_bumps"
          elsif build.revision == old.revision && build.rebuild > old.rebuild
            "bottle_rebuilds"
          end
        end
        if (version_change = (%w[major minor patch other] & changed).first)
          events << version_change
        end
        events.concat(changed & %w[revision_bumps bottle_rebuilds])
        if current.values.any?(&:error)
          events << "unreadable"
          package.unknown_at = [package.unknown_at, timestamp].max
        end
        if events.intersect?(%w[added major minor patch other revision_bumps])
          package.updated_at = [package.updated_at, timestamp].max
        end
        if counts
          events.compact.each { |event| counts[event] = counts.fetch(event, 0) + 1 }
          counts["versions"] = counts.fetch("versions", 0) + (observed - package.versions).length
        end
        package.versions |= observed
        package.blob = change.blob
        package.builds = current
        state.packages[change.path] = package
      end
    end
  end
end
