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
        repology_latest_is_a_version = repology_latest.is_a?(Version)

        system_options = version_systems(formula_or_cask)

        system_options.each do |os, arch, version_key|
          SimulateSystem.with(os:, arch:) do
            loaded_formula_or_cask = formula_or_cask.is_a?(Formula) ? formula_or_cask : formula_or_cask.refresh_copy
            current_version_value = case loaded_formula_or_cask
            when Formula
              loaded_formula_or_cask.stable&.version || raise("unexpected nil stable version")
            when Cask::Cask
              next unless (loaded_version = loaded_formula_or_cask.version)

              Version.new(loaded_version)
            end

            deprecated[version_key] = loaded_formula_or_cask.deprecated?

            livecheck_latest, cooldown_skipped = livecheck_result(loaded_formula_or_cask, current_version_value)
            cooldown_skipped_versions[version_key] = cooldown_skipped if cooldown_skipped
            repology = repology_latest if repology_latest_is_a_version && !loaded_formula_or_cask.livecheck_defined?
            new_version_value = upstream_version(formula_or_cask, current_version_value, livecheck_latest, repology)

            # Store old and new versions
            current_versions[version_key] = current_version_value
            new_versions[version_key] = new_version_value
          end
        end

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
          current_versions = { general: current_versions[single_arch] }
          new_versions = { general: new_versions[single_arch] }
          cooldown_skipped_versions = { general: cooldown_skipped_versions[single_arch] }.compact
        else
          [current_versions, new_versions, cooldown_skipped_versions].each do |versions|
            next if versions[:arm].blank? || versions[:arm] != versions[:intel]

            versions.replace(general: versions[:arm])
          end
        end

        current_version = BumpVersionParser.new(general:     current_versions[:general],
                                                arm:         current_versions[:arm],
                                                intel:       current_versions[:intel],
                                                linux_arm:   current_versions[:linux_arm],
                                                linux_intel: current_versions[:linux_intel])

        begin
          new_version = BumpVersionParser.new(general:     new_versions[:general],
                                              arm:         new_versions[:arm],
                                              intel:       new_versions[:intel],
                                              linux_arm:   new_versions[:linux_arm],
                                              linux_intel: new_versions[:linux_intel])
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

        # Collect resource version info for formulae with resources that have
        # explicit livecheck blocks, only when the formula has a newer version
        resource_versions =
          if formula_or_cask.is_a?(Formula) &&
             (new_version_general = new_version.general).is_a?(Version) &&
             (current_version_general = current_version.general) &&
             new_version_general > current_version_general
            collect_resource_versions(formula_or_cask, new_version_general.to_s)
          else
            []
          end

        if !args.no_pull_requests? &&
           !newer_than_upstream.all? { |_k, v| v == true }
          pull_request_version = pull_request_version_for_bump(new_version, current_version)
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

      sig { params(new_version: BumpVersionParser, current_version: BumpVersionParser).returns(T.nilable(String)) }
      def pull_request_version_for_bump(new_version, current_version)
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
    end
  end
end
