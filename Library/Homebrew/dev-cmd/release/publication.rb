# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Release
      sig { override.void }
      def run
        if Homebrew::EnvConfig.no_auto_update? || args.major? || args.minor?
          SystemCommand.safe_system "git", "-C", HOMEBREW_REPOSITORY, "fetch", "origin"
        end

        require "utils/github"

        check_release_blockers

        begin
          latest_release = GitHub.get_latest_release "Homebrew", "brew"
        rescue GitHub::API::HTTPNotFoundError
          odie "No existing releases found!"
        end
        latest_version = Version.new latest_release["tag_name"]

        if args.major? || args.minor?
          one_month_ago = Date.today << 1
          latest_major_minor_release = begin
            GitHub.get_release "Homebrew", "brew", "#{latest_version.major_minor}.0"
          rescue GitHub::API::HTTPNotFoundError
            nil
          end

          if latest_major_minor_release.blank?
            opoo "Unable to determine the release date of the latest major/minor release."
          elsif Date.parse(latest_major_minor_release["published_at"]) > one_month_ago
            odie "The latest major/minor release was less than one month ago."
          end
        end

        new_version = if args.major?
          Version.new "#{latest_version.major.to_i.succ}.0.0"
        elsif args.minor?
          Version.new "#{latest_version.major}.#{latest_version.minor.to_i.succ}.0"
        else
          Version.new "#{latest_version.major}.#{latest_version.minor}.#{latest_version.patch.to_i.succ}"
        end.to_s

        if args.major? || args.minor?
          latest_major_minor_version = "#{latest_version.major}.#{latest_version.minor.to_i}.0"
          ohai "Release notes since #{latest_major_minor_version} for #{new_version} blog post:"
          # release notes without usernames, new contributors, or extra lines
          puts GitHub.generate_release_notes("Homebrew", "brew", new_version,
                                             previous_tag: latest_major_minor_version)["body"]
                     .scan(/^\* (.*) by @[\w-]+ in (.*)$/)
                     .map { |title, url| "- [#{title}](#{url})" }
                     .sort

          release_sponsors = Utils.safe_popen_read(
            "git", "-C", HOMEBREW_REPOSITORY, "show", "origin/main:README.md"
          )[
            %r{<!-- release-sponsors -->\n(.*?)<!-- /release-sponsors -->}m, 1
          ].to_s.scan(/\[!\[((?:\\.|[^\]\\])+)\]\(/).flatten.uniq
          if release_sponsors.present?
            puts "\nThanks to our top sponsors, #{Utils::Text.to_sentence(release_sponsors)}, " \
                 "for supporting Homebrew."
          end
        end

        ohai "Generating release notes for #{new_version}"
        release_notes = if args.major? || args.minor?
          "Release notes for this release can be found on the [Homebrew blog](https://brew.sh/blog/#{new_version}).\n"
        else
          ""
        end
        release_notes += GitHub.generate_release_notes("Homebrew", "brew", new_version,
                                                       previous_tag: latest_version.to_s)["body"]

        puts release_notes
        puts

        unless args.force?
          opoo "Use `brew release --force` to trigger the release workflow and create the draft release."
          return
        end

        existing_releases = begin
          matching_releases(new_version)
        rescue *GitHub::API::ERRORS => e
          odie "Unable to check existing releases: #{e.message}!"
        end

        if existing_releases.present?
          draft_releases, published_releases = existing_releases.partition { |release| release["draft"] }
          odie [
            release_conflict_message(draft_releases, new_version, draft: true),
            release_conflict_message(published_releases, new_version, draft: false),
          ].compact.join("\n")
        end

        current_sha = release_commit
        release_workflow = "release.yml"

        dispatch_time = Time.now
        ohai "Triggering release workflow for #{new_version}..."
        begin
          GitHub.workflow_dispatch_event("Homebrew", "brew", release_workflow, "main", tag: new_version)
        rescue *GitHub::API::ERRORS => e
          odie "Unable to trigger workflow: #{e.message}!"
        end

        run_conclusion = wait_for_release_workflow(release_workflow, current_sha, dispatch_time)
        odie "Workflow completed with status: #{run_conclusion}!" if run_conclusion != "success"

        puts
        ohai "Release created at:"
        releases_page_url = "https://github.com/Homebrew/brew/releases"
        release_url = begin
          latest_matching_release(new_version)&.fetch("html_url", nil) || releases_page_url
        rescue *GitHub::API::ERRORS => e
          opoo "Unable to locate created release: #{e.message}"
          releases_page_url
        end
        puts "  #{Formatter.url(release_url)}"
        Utils::Browser.open release_url
      end
    end
  end
end
