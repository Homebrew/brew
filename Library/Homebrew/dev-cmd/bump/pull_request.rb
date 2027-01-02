# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Bump
      sig {
        params(
          formula_or_cask: T.any(Formula, Cask::Cask),
          name:            String,
          repositories:    T::Array[T::Hash[String, T.untyped]],
          ambiguous_cask:  T::Boolean,
        ).void
      }
      def retrieve_and_display_info_and_open_pr(formula_or_cask, name, repositories, ambiguous_cask: false)
        version_info = retrieve_versions_by_arch(formula_or_cask:, repositories:)

        multiple_versions = version_info.multiple_versions
        current_version = version_info.current_version
        new_version = version_info.new_version
        newer_than_upstream = version_info.newer_than_upstream
        duplicate_pull_requests = version_info.duplicate_pull_requests
        open_bump_pull_requests = version_info.open_bump_pull_requests

        versions_equal = (new_version == current_version)
        all_newer_than_upstream = newer_than_upstream.values.all?

        title_name = ambiguous_cask ? "#{name} (cask)" : name
        display_versions(formula_or_cask, title_name, version_info)
        if formula_or_cask.is_a?(Formula) && formula_or_cask.synced_with_other_formulae?
          # `bump-formula-pr --bump-synced` expects this list to include the formula itself.
          outdated_synced_formulae = synced_with(formula_or_cask, new_version.general)
          display_version_syncing(title_name, outdated_synced_formulae - [formula_or_cask.name])
        end

        # Display resource version info for formulae
        display_resource_versions(version_info.resource_versions)

        can_bump = display_existing_pull_requests(
          version_info, new_version, versions_equal:, all_newer_than_upstream:
        )

        return if !can_bump || (!args.open_pr? && !args.write_pr_to)

        if GitHub.too_many_open_prs?(formula_or_cask.tap)
          odie "You have too many PRs open: close or merge some first!"
        end

        explain_repology_version(formula_or_cask, title_name, version_info)
        if new_version.blank? || versions_equal ||
           (!new_version.general.is_a?(Version) && !multiple_versions[:new])
          return
        end

        return if duplicate_pull_requests.present? || open_bump_pull_requests.present?

        version_args = version_args_for_bump(current_version:, new_version:, multiple_versions:, name:)
        return if version_args.blank?

        run_bump_pr(formula_or_cask, version_info, version_args, outdated_synced_formulae)
      end

      private

      sig {
        params(version_info: Homebrew::DevCmd::Bump::VersionBumpInfo, new_version: Homebrew::BumpVersionParser,
               versions_equal: T::Boolean, all_newer_than_upstream: T::Boolean)
          .returns(T::Boolean)
      }
      def display_existing_pull_requests(version_info, new_version, versions_equal:, all_newer_than_upstream:)
        can_bump = !message?(new_version.general) && !all_newer_than_upstream
        if can_bump && !args.no_pull_requests? && !versions_equal
          display_pull_requests(version_info)
        end

        can_bump
      end

      sig { params(version_info: VersionBumpInfo).void }
      def display_pull_requests(version_info)
        duplicate_pull_requests = version_info.duplicate_pull_requests
        open_bump_pull_requests = version_info.open_bump_pull_requests

        duplicates = duplicate_pull_requests || "none"
        puts "Duplicate pull requests:  #{duplicates}"
        return if duplicate_pull_requests

        open_bumps = open_bump_pull_requests || "none"
        puts "Open bump pull requests:  #{open_bumps}"
      end

      sig {
        params(formula_or_cask: T.any(Formula, Cask::Cask), title_name: String, version_info: VersionBumpInfo)
          .void
      }
      def explain_repology_version(formula_or_cask, title_name, version_info)
        repology_latest = version_info.repology_latest
        current_version = version_info.current_version
        new_version = version_info.new_version
        if repology_latest.is_a?(Version) &&
           current_version.general &&
           new_version.general &&
           repology_latest > current_version.general &&
           repology_latest > new_version.general &&
           formula_or_cask.livecheck_defined?
          puts "#{title_name} was not bumped to the Repology version because it has a `livecheck` block."
        end
      end

      sig {
        params(formula_or_cask: T.any(Formula, Cask::Cask), version_info: VersionBumpInfo,
               version_args: T::Array[String], outdated_synced_formulae: T.nilable(T::Array[String]))
          .void
      }
      def run_bump_pr(formula_or_cask, version_info, version_args, outdated_synced_formulae)
        bump_pr_args = [
          "bump-#{version_info.type}-pr",
          formula_or_cask.full_name,
          *version_args,
          "--no-browse",
          "--message=Created by `brew bump`",
        ]

        bump_pr_args << "--write-pr-to=#{args.write_pr_to}" if args.write_pr_to
        bump_pr_args << "--no-fork" if args.no_fork?

        if args.bump_synced? && outdated_synced_formulae.present?
          bump_pr_args << "--bump-synced=#{outdated_synced_formulae.join(",")}"
        end

        resource_versions = version_info.resource_versions
        # Pass all livecheck-checked resources to bump-formula-pr, including
        # up-to-date and failed ones, so it can track what was checked
        if version_info.type == :formula && !resource_versions.empty?
          require "json"
          resource_data = resource_versions.map do |rv|
            { name: rv.name, current_version: rv.current_version, latest_version: rv.latest_version }
          end
          bump_pr_args << "--resource-versions=#{resource_data.to_json}"
        end

        result = system HOMEBREW_BREW_FILE, *bump_pr_args
        Homebrew.failed = true unless result
      end

      sig { params(title_name: String, formulae: T::Array[String]).void }
      def display_version_syncing(title_name, formulae)
        return if args.bump_synced? || formulae.empty?

        puts <<~EOS
          Version syncing:          #{title_name} version should be kept in sync with
                                    #{formulae.join(", ")}.
        EOS
      end

      sig { params(resource_versions: T::Array[ResourceVersionInfo]).void }
      def display_resource_versions(resource_versions)
        puts "Resources with livecheck:" unless resource_versions.empty?
        resource_versions.each do |rv|
          status = if rv.latest_version.nil?
            "#{Tty.red}unable to get versions#{Tty.reset}"
          elsif rv.newer_than_upstream
            "#{Tty.red}#{rv.current_version}#{Tty.reset} -> #{rv.latest_version}#{NEWER_THAN_UPSTREAM_MSG}"
          elsif rv.outdated
            "#{rv.current_version} -> #{Tty.green}#{rv.latest_version}#{Tty.reset}"
          else
            "#{rv.current_version} -> #{rv.latest_version}"
          end
          puts "  #{rv.name}: #{status}"
          next unless (error = rv.error)

          GitHub::Actions.without_workflow_commands do
            puts Tty.strip_ansi(error).gsub(/^/, "    ")
          end
        end
      end
    end
  end
end
