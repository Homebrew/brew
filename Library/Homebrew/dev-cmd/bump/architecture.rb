# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Bump
      sig {
        params(
          formula_or_cask: T.any(Formula, Cask::Cask),
          repositories:    T::Array[T::Hash[String, T.untyped]],
        ).returns(VersionBumpInfo)
      }
      def retrieve_versions_by_arch(formula_or_cask:, repositories:)
        type, version_name = if formula_or_cask.is_a?(Formula)
          [:formula, "formula version:"]
        else
          [:cask, "cask version:   "]
        end

        deprecated = {}
        current_versions = {}
        new_versions = {}
        cooldown_skipped_versions = {}

        repology_latest = repositories.present? ? Repology.latest_version(repositories) : "not found"

        system_options = version_systems(formula_or_cask)

        system_options.each do |os, arch, version_key|
          SimulateSystem.with(os:, arch:) do
            loaded_formula_or_cask = formula_or_cask.is_a?(Formula) ? formula_or_cask : formula_or_cask.refresh_copy
            current_version_value = current_package_version(loaded_formula_or_cask)
            next unless current_version_value

            deprecated[version_key] = loaded_formula_or_cask.deprecated?

            livecheck_latest, cooldown_skipped = livecheck_result(loaded_formula_or_cask, current_version_value)
            cooldown_skipped_versions[version_key] = cooldown_skipped if cooldown_skipped
            repology = repology_version(repology_latest, loaded_formula_or_cask)
            new_version_value = upstream_version(formula_or_cask, current_version_value, livecheck_latest, repology)

            # Store old and new versions
            current_versions[version_key] = current_version_value
            new_versions[version_key] = new_version_value
          end
        end

        consolidate_versions!(current_versions, new_versions, cooldown_skipped_versions, system_options)

        current_version = parse_versions(current_versions)

        begin
          new_version = parse_versions(new_versions)
        rescue
          # When livecheck fails, we fail gracefully. Otherwise VersionParser
          # will raise a usage error
          new_version = BumpVersionParser.new(general: "unable to get versions")
        end

        compare_versions(current_version, new_version, formula_or_cask) =>
          { multiple_versions:, newer_than_upstream: }
        if !multiple_versions[:current] && deprecated[:general].nil?
          deprecated = { general: deprecated.value?(true) }
        end

        resource_versions = resource_updates(formula_or_cask, current_version, new_version)

        if !args.no_pull_requests? && !newer_than_upstream.values.all?
          pull_request_version = pull_request_version(current_version, new_version)
          if pull_request_version
            duplicate_pull_requests = retrieve_pull_requests(formula_or_cask, version: pull_request_version)

            open_bump_pull_requests = if duplicate_pull_requests.nil?
              retrieve_pull_requests(formula_or_cask, state: "open")
            end
          end
        end

        VersionBumpInfo.new(
          type:,
          deprecated:,
          multiple_versions:,
          version_name:,
          current_version:,
          new_version:,
          resource_versions:,
          repology_latest:,
          newer_than_upstream:,
          cooldown_skipped_versions:,
          duplicate_pull_requests:,
          open_bump_pull_requests:,
        )
      end

      private

      sig {
        params(repology_latest: T.any(Version, String), loaded_formula_or_cask: T.any(Formula, Cask::Cask))
          .returns(T.nilable(Version))
      }
      def repology_version(repology_latest, loaded_formula_or_cask)
        repology_latest if repology_latest.is_a?(Version) && !loaded_formula_or_cask.livecheck_defined?
      end

      sig { params(current_version: BumpVersionParser, new_version: BumpVersionParser).returns(T.nilable(String)) }
      def pull_request_version(current_version, new_version)
        # Prefer ARM for the pull request version, matching bump-cask-pr.
        [
          [new_version.arm, current_version.arm],
          [new_version.intel, current_version.intel],
          [new_version.linux_arm, current_version.linux_arm],
          [new_version.linux_intel, current_version.linux_intel],
          [new_version.general, current_version.general],
        ].find do |candidate, current|
          candidate && !message?(candidate) && candidate != current
        end&.first&.to_s
      end

      sig {
        params(current_versions:          T::Hash[Symbol, T.nilable(T.any(String, Version))],
               new_versions:              T::Hash[Symbol, T.nilable(T.any(String, Version))],
               cooldown_skipped_versions: T::Hash[Symbol, T.nilable(T.any(String, Version))],
               system_options:            T::Array[[T.nilable(Symbol), Symbol, Symbol]]).void
      }
      def consolidate_versions!(current_versions, new_versions, cooldown_skipped_versions, system_options)
        # Collapse identical platform results to `general`
        # only when every platform returned a result.
        if system_options.any? { |os,| os }
          [new_versions, cooldown_skipped_versions].each do |versions|
            values = versions.values.compact
            next if values.size != system_options.size || !values.uniq.one?

            versions.replace(general: values.first)
          end
        # Consolidate into a single general version when only one architecture
        # has a version or when the arm and intel versions are identical, as
        # happens with casks where only the checksums differ.
        elsif current_versions.one? && !current_versions.key?(:general)
          single_arch = current_versions.keys.fetch(0)
          current_versions.replace(general: current_versions[single_arch])
          new_versions.replace(general: new_versions[single_arch])
          cooldown_skipped_versions.replace({ general: cooldown_skipped_versions[single_arch] }.compact)
        else
          [current_versions, new_versions, cooldown_skipped_versions].each do |versions|
            next if versions[:arm].blank? || versions[:arm] != versions[:intel]

            versions.replace(general: versions[:arm])
          end
        end
      end

      sig {
        params(formula_or_cask: T.any(Formula, Cask::Cask), current_version: BumpVersionParser,
               new_version: BumpVersionParser)
          .returns(T::Array[ResourceVersionInfo])
      }
      def resource_updates(formula_or_cask, current_version, new_version)
        # Collect resource version info for formulae with resources that have
        # explicit livecheck blocks, only when the formula has a newer version
        return [] unless formula_or_cask.is_a?(Formula)

        latest = new_version.general
        current = current_version.general
        return [] if !latest.is_a?(Version) || !current || latest <= current

        collect_resource_versions(formula_or_cask, latest.to_s)
      end

      sig { params(package: T.any(Formula, Cask::Cask)).returns(T.nilable(Version)) }
      def current_package_version(package)
        case package
        when Formula
          package.stable&.version || raise("unexpected nil stable version")
        when Cask::Cask
          return unless (loaded_version = package.version)

          Version.new(loaded_version)
        end
      end

      sig { params(versions: T::Hash[Symbol, T.nilable(T.any(String, Version))]).returns(BumpVersionParser) }
      def parse_versions(versions)
        BumpVersionParser.new(general: versions[:general], arm: versions[:arm], intel: versions[:intel],
                              linux_arm: versions[:linux_arm], linux_intel: versions[:linux_intel])
      end
    end
  end
end
