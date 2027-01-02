# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class UpdateReport
      private

      sig { void }
      def output_update_report
        args = self.args
        initial_messages

        apply_redirected_remotes
        tap_or_untap_core_taps_if_necessary

        revisions = [ENV["HOMEBREW_UPDATE_BEFORE"].to_s, ENV["HOMEBREW_UPDATE_AFTER"].to_s]
        odie "update-report should not be called directly!" unless revisions.all?(Reporter::REVISION_REGEX)
        initial_revision, current_revision = revisions

        brew_updated = initial_revision != current_revision
        old_tag, new_tag = report_brew_update(initial_revision, current_revision) if brew_updated

        # Check if we can parse the JSON and do any Ruby-side follow-up.
        Homebrew::API.write_names_and_aliases unless Homebrew::EnvConfig.no_install_from_api?

        Homebrew.failed = true if ENV["HOMEBREW_UPDATE_FAILED"]
        migrate_caskroom_caskfiles_to_json
        migrate_cellar_formulae_to_json
        return if Homebrew::EnvConfig.disable_load_formula?

        hub = ReporterHub.new

        updated_taps = updated_taps(hub)
        unless updated_taps.empty?
          auto_update_header
          tap_count = Utils.pluralize("tap", updated_taps.count, include_count: true)
          puts "Updated #{tap_count} (#{Utils::Text.to_sentence(updated_taps)})."
        end

        updated = brew_updated || updated_taps.present?
        report_tap_changes(hub, updated:)

        if brew_updated
          warn_if_branch_not_updated("Homebrew/brew", GitRepository.new(HOMEBREW_REPOSITORY), current_revision)
        end
        warn_if_tap_branches_not_updated

        refresh_after_update(args, updated:)

        # Only prewarm when the update changed `Library/Homebrew/vendor`:
        # portable Ruby bumps rotate the whole Bootsnap cache key and
        # vendored gem bumps rewrite gem trees this run never loads, while
        # for code-only updates this run has already recompiled most of
        # what the next command needs.
        if !args.auto_update? && brew_updated &&
           !SystemCommand.quiet_system("git", "-C", HOMEBREW_REPOSITORY.to_s, "diff", "--quiet", "--end-of-options",
                                       initial_revision, current_revision, "--", "Library/Homebrew/vendor")
          Homebrew::Bootsnap.prewarm!
        end

        missing_branches = report_missing_branches?

        return if new_tag.blank? || new_tag == old_tag || args.quiet?

        report_release_notes(new_tag, old_tag, missing_branches)
      end

      sig { params(args: Homebrew::Cmd::UpdateReport::Args, updated: T::Boolean).void }
      def refresh_after_update(args, updated:)
        puts if updated && args.auto_update?

        Homebrew::Reinstall.reinstall_pkgconf_if_needed!

        Commands.rebuild_commands_completion_list
        link_completions_manpages_and_docs
        Tap.installed.each(&:link_completions_and_manpages)
      end

      sig { returns(T::Boolean) }
      def report_missing_branches?
        failed_fetch_dirs = ENV["HOMEBREW_MISSING_REMOTE_REF_DIRS"].to_s.split("\n")
        return false if failed_fetch_dirs.empty?

        failed_taps = failed_fetch_dirs.map { |dir| Tap.from_path(dir) }.join("\n  ")
        ofail <<~EOS
          Could not find the configured remote branches for these taps:
            #{failed_taps}
          The branches may have been renamed or deleted. Run `brew tap --repair`.
        EOS
        true
      end

      sig { params(initial_revision: String, current_revision: String).returns([T.nilable(String), String]) }
      def report_brew_update(initial_revision, current_revision)
        auto_update_header

        old_tag = Settings.read "latesttag"

        new_tag = Utils.popen_read(
          "git", "-C", HOMEBREW_REPOSITORY, "tag", "--list", "--sort=-version:refname", "*.*"
        ).lines.fetch(0).chomp

        Settings.write "latesttag", new_tag if new_tag != old_tag

        initial_version = shorten_revision(initial_revision)
        current_version = shorten_revision(current_revision)
        if new_tag != old_tag
          initial_version = "#{old_tag} (#{initial_version})" if old_tag.present?
          current_version = "#{new_tag} (#{current_version})"
        end
        ohai "Updated Homebrew from #{initial_version} to #{current_version}."
        [old_tag, new_tag]
      end

      sig { params(new_tag: String, old_tag: T.nilable(String), missing_branches: T::Boolean).void }
      def report_release_notes(new_tag, old_tag, missing_branches)
        # An auto-update's report already ends with a blank line.
        puts if !args.auto_update? || missing_branches

        new_version = ::Version.new(new_tag)
        if new_version.major_minor > ::Version.new(old_tag || "0").major_minor
          puts <<~EOS
            The #{new_version.major_minor}.0 release notes are available on the Homebrew Blog:
              #{Formatter.url("https://brew.sh/blog/#{new_version.major_minor}.0")}
          EOS
        end

        puts <<~EOS unless new_version.patch.to_i.zero?
          The #{new_tag} changelog can be found at:
            #{Formatter.url("https://github.com/Homebrew/brew/releases/tag/#{new_tag}")}
        EOS
        # The command that auto-updated prints its own output next.
        puts if args.auto_update?
      end

      sig { void }
      def warn_if_tap_branches_not_updated
        # Unlike the reports above, include the core taps as `update.sh` also
        # updates their Git repositories when installing from the API.
        Tap.installed.select(&:git?).each do |tap|
          tap_current_revision = ENV.fetch("HOMEBREW_UPDATE_AFTER#{tap.repository_var_suffix}", nil)
          next if tap_current_revision.nil? ||
                  tap_current_revision == ENV.fetch("HOMEBREW_UPDATE_BEFORE#{tap.repository_var_suffix}", nil)

          warn_if_branch_not_updated(tap.name, tap.git_repository, tap_current_revision)
        end
      end

      sig { params(hub: ReporterHub, updated: T::Boolean).void }
      def report_tap_changes(hub, updated:)
        unless updated
          puts "Already up-to-date." if !args.auto_update? && !ENV["HOMEBREW_UPDATE_FAILED"] && !args.quiet?
          return
        end
        if hub.empty?
          puts no_changes_message unless args.quiet?
          return
        end

        if ENV.fetch("HOMEBREW_UPDATE_REPORT_ONLY_INSTALLED", false)
          opoo "HOMEBREW_UPDATE_REPORT_ONLY_INSTALLED is now the default behaviour, " \
               "so you can unset it from your environment."
        end

        hub.dump(auto_update: args.auto_update?) unless args.quiet?
        hub.reporters.each(&:migrate_tap_migration)
        hub.migrate_cask_renames
        hub.reporters.each { |r| r.migrate_formula_rename(force: args.force?, verbose: args.verbose?) }

        CacheStoreDatabase.use(:descriptions) do |db|
          DescriptionCacheStore.new(T.cast(db, CacheStoreDatabase[String, T.anything]))
                               .update_from_report!(hub)
        end
        CacheStoreDatabase.use(:cask_descriptions) do |db|
          CaskDescriptionCacheStore.new(T.cast(db, CacheStoreDatabase[String, T.anything]))
                                   .update_from_report!(hub)
        end
      end
    end
  end
end
