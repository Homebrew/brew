# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class BumpFormulaPr
      sig { override.void }
      def run
        Utils::GemSetup.install_bundler_gems!(groups: ["ast"])
        require "utils/ast"
        require "utils/pypi"

        if args.revision.present? && args.tag.nil? && args.version.nil?
          raise UsageError, "`--revision` must be passed with either `--tag` or `--version`!"
        end

        # As this command is simplifying user-run commands then let's just use a
        # user path, too.
        ENV["PATH"] = PATH.new(ORIGINAL_PATHS).to_s

        # Use the user's browser, too.
        ENV["BROWSER"] = Homebrew::EnvConfig.browser

        @tap_retried = T.let(false, T.nilable(T::Boolean))
        begin
          formula = args.named.to_formulae.first
          raise FormulaUnspecifiedError if formula.blank?

          raise ArgumentError, "This formula is disabled!" if DeprecateDisable.disabled_on_all_platforms?(formula)
          if formula.deprecation_reason == :does_not_build
            raise ArgumentError, "This formula is deprecated and does not build!"
          end

          tap = formula.tap
          raise ArgumentError, "This formula is not in a tap!" if tap.blank?
          raise ArgumentError, "This formula's tap is not a Git repository!" unless tap.git?
        rescue ArgumentError => e
          odie e.message if @tap_retried

          CoreTap.instance.install(force: true)
          @tap_retried = true
          retry
        end

        Homebrew::Bump.check_not_autobumped!(tap, formula.name, type: "formula")

        if !args.write_only? && GitHub.too_many_open_prs?(tap)
          odie "You have too many PRs open: close or merge some first!"
        end

        formula_spec = formula.stable
        odie "#{formula}: no stable specification found!" if formula_spec.blank?

        # This will be run by `brew audit` later so run it first to not start
        # spamming during normal output.
        Utils::GemSetup.install_bundler_gems!(groups: ["audit", "style"]) unless args.no_audit?

        tap_remote_repo = tap.remote_repository
        odie "#{tap.name} tap does not have a remote repository!" if tap_remote_repo.nil?

        check_pull_requests(formula, tap_remote_repo, state: "open") unless args.write_only?

        all_formulae = []
        if args.bump_synced.present?
          Array(args.bump_synced).each do |formula_name|
            all_formulae << formula_name
          end
        else
          all_formulae << args.named.first.to_s
        end

        return if all_formulae.empty?

        added_release_info = Set.new
        patch_inclusion = GitHub::PatchInclusion.new

        undo = T.let([], T::Array[T.proc.void])
        commits = all_formulae.map do |formula_name|
          prepare_formula_bump(formula_name, formula, tap, tap_remote_repo, added_release_info:, patch_inclusion:,
                               undo:)
        end

        restore_on_audit_failure = !args.dry_run? && !args.write_only?
        commits.each do |commit|
          commit_formula = Formula[commit.formula_name]
          # For each formula, run `brew audit` to check for any issues.
          next unless run_audit(commit_formula, commit.additional_files, undo:,
                                skip_synced_versions: args.bump_synced.present?)

          odie "`brew audit` failed for #{commit.formula_name}!"
        end

        restore_on_audit_failure = false
        new_formula_version = commits.fetch(0).new_version

        pr_title = if args.bump_synced.nil?
          "#{formula.name} #{new_formula_version}"
        else
          maximum_characters_in_title = 72
          max = maximum_characters_in_title - new_formula_version.to_s.length - 1
          synced_formulae = Formatter.truncate(Array(args.bump_synced).join(" "), max:)
          "#{synced_formulae} #{new_formula_version}"
        end

        pr_message = Homebrew::Bump.pr_message("bump-formula-pr", user_message: args.message)
        commits.each do |commit|
          next if commit.formula_pr_message.empty?

          pr_message += "<h4>#{commit.formula_name}</h4>" if commits.length != 1
          pr_message += "#{commit.formula_pr_message}<hr>"
        end

        if (directory = args.write_pr_to)
          formulae = commits.to_h do |commit|
            [commit.sourcefile_path.basename(".rb").to_s, commit.sourcefile_path.read]
          end
          path = Pathname(directory)
          path.mkpath
          proposal = { base: tap.git_head, version: new_formula_version.to_s,
                       title: pr_title, body: pr_message, formulae: }
          (path/"#{formula.name}.json").atomic_write(JSON.generate(proposal))
          return
        end

        return if args.write_only? && !args.commit?

        url = Homebrew::Bump.create_pr(
          Homebrew::Bump::BumpInfo.new(
            package_tap: tap,
            branch_name: "bump-#{formula.name}-#{new_formula_version}",
            pr_title:,
            pr_message:,
            commits:     commits.map do |commit|
              Homebrew::Bump::Commit.new(
                sourcefile_path:  commit.sourcefile_path,
                old_contents:     commit.old_contents,
                commit_message:   commit.commit_message,
                additional_files: commit.additional_files || [],
              )
            end,
          ),
          dry_run:  args.dry_run?,
          no_fork:  args.no_fork? || args.write_only?,
          fork_org: args.fork_org,
          commit:   args.commit?,
        )
        return if url.blank?

        if args.no_browse?
          puts url
        else
          Utils::Browser.open url
        end
      ensure
        restore_checkout(undo) if undo && (args.write_pr_to || restore_on_audit_failure)
      end
    end
  end
end
