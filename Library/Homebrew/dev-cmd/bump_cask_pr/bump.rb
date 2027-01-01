# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class BumpCaskPr
      sig { override.void }
      def run
        # This will be run by `brew audit` or `brew style` later so run it first to
        # not start spamming during normal output.
        setup_bump_environment

        # Use the user's browser, too.
        ENV["BROWSER"] = EnvConfig.browser

        cask, tap = cask_to_bump

        new_version, new_hash, new_base_url = bump_parameters
        check_throttle(cask, new_version:)
        check_pull_requests(cask, new_version:) unless args.write_only?

        branch_name, commit_message = branch_and_commit_message(
          cask, new_version, update_url: !new_base_url.nil?, update_checksum: !new_hash.nil?
        )

        sourcefile_path = cask.sourcefile_path
        raise "unexpected nil cask.sourcefile_path" unless sourcefile_path

        old_contents = sourcefile_path.read
        new_contents = old_contents

        if new_base_url
          cask_ast = Utils::AST::CaskAST.new(new_contents)
          cask_ast.replace_first_stanza_value(:url, new_base_url.to_s)
          new_contents = cask_ast.process
        end

        if new_version.present?
          before_contents = new_contents
          new_contents = replace_version_and_checksum(cask, new_hash, new_version, new_contents)
          raise "Unable to update cask" if new_contents == before_contents
        end

        # We should have already thrown UsageError above if there's nothing to update
        raise "Expected to have a commit message" if commit_message.nil?

        sourcefile_path.atomic_write(new_contents) unless args.dry_run?

        audit_exceptions = []
        if ENV["HOMEBREW_TEST_BOT_AUTOBUMP"].present?
          audit_exceptions.push("min_os", "rosetta", "signing")
          run_cask_audit_fix(cask)
        end
        run_cask_audit(cask, old_contents, audit_exceptions)
        run_cask_style(cask, old_contents)

        pr_message = Homebrew::Bump.pr_message("bump-cask-pr", user_message: args.message)
        if (directory = args.write_pr_to)
          proposal = { base: tap.git_head, version: new_version.primary_version.to_s, title: commit_message,
                       body: pr_message, casks: { cask.token => sourcefile_path.read } }
          sourcefile_path.atomic_write(old_contents)
          path = Pathname(directory)
          path.mkpath
          (path/"#{cask.token}.json").atomic_write(JSON.generate(proposal))
          return
        end

        return if args.write_only? && !args.commit?

        url = Homebrew::Bump.create_pr(
          Homebrew::Bump::BumpInfo.new(
            package_tap: tap,
            branch_name:,
            pr_title:    commit_message,
            pr_message:,
            commits:     [
              Homebrew::Bump::Commit.new(
                sourcefile_path:,
                old_contents:,
                commit_message:,
              ),
            ],
          ),
          dry_run:  args.dry_run?,
          no_fork:  args.no_fork? || args.write_only?,
          fork_org: args.fork_org,
          commit:   args.commit?,
        )
        return if url.blank?

        return puts url if args.no_browse?

        Utils::Browser.open url
      end

      private

      sig { void }
      def setup_bump_environment
        gem_groups = ["ast"]
        gem_groups << "style" if !args.no_audit? || !args.no_style?
        gem_groups << "audit" unless args.no_audit?
        Utils::GemSetup.install_bundler_gems!(groups: gem_groups)
        require "utils/ast"

        # As this command is simplifying user-run commands then let's just use a
        # user path, too.
        ENV["PATH"] = PATH.new(ORIGINAL_PATHS).to_s
      end

      sig { returns([Cask::Cask, Tap]) }
      def cask_to_bump
        retried = T.let(false, T::Boolean)
        cask = begin
          args.named.to_casks.fetch(0)
        rescue Cask::CaskUnavailableError
          raise if retried

          CoreCaskTap.instance.install(force: true)
          retried = true
          retry
        end

        tap = cask.tap
        odie "This cask is not in a tap!" if tap.nil?

        odie "This cask's tap is not a Git repository!" unless tap.git?

        Homebrew::Bump.check_not_autobumped!(tap, cask.token, type: "cask")

        if !args.write_only? && GitHub.too_many_open_prs?(tap)
          odie "You have too many PRs open: close or merge some first!"
        end

        [cask, tap]
      end

      sig { returns(T.nilable(T.any(String, Symbol))) }
      def new_checksum
        checksum = args.sha256
        return unless checksum

        raise UsageError, "`--sha256` must not be empty." if checksum.blank?

        ["no_check", ":no_check"].include?(checksum) ? :no_check : checksum
      end

      sig {
        params(cask: Cask::Cask, new_version: BumpVersionParser, update_url: T::Boolean, update_checksum: T::Boolean)
          .returns([String, T.nilable(String)])
      }
      def branch_and_commit_message(cask, new_version, update_url:, update_checksum:)
        branch_name = "bump-#{cask.token}"
        commit_message = "#{cask.token}: update URL" if update_url
        branch_version = new_version.primary_version
        if branch_version.is_a?(Cask::DSL::Version)
          commit_version = shortened_version(branch_version, cask:)
          branch_name += "-#{branch_version.tr(",:", "-")}"
          commit_message ||= "#{cask.token} #{commit_version}"

          # Append an arch-only suffix to the branch name and parenthetical to
          # the commit title if the cask is multi-arch but only one arch is
          # being updated
          if new_version.arm && !new_version.intel
            branch_name += "-arm-only"
            commit_message += " (arm only)"
          elsif new_version.intel && !new_version.arm
            branch_name += "-intel-only"
            commit_message += " (intel only)"
          end
        end

        commit_message ||= "#{cask.token}: update checksum" if update_checksum
        [branch_name, commit_message]
      end

      sig { returns([BumpVersionParser, T.nilable(T.any(String, Symbol)), T.nilable(URI::Generic)]) }
      def bump_parameters
        new_version = BumpVersionParser.new(
          general:     args.version,
          intel:       args.version_intel,
          arm:         args.version_arm,
          linux_arm:   args.version_linux_arm,
          linux_intel: args.version_linux_intel,
        )

        new_hash = new_checksum
        new_base_url = new_download_url

        raise UsageError, "`--write-pr-to` requires a new version." if args.write_pr_to && new_version.blank?

        [new_version, new_hash, new_base_url]
      end
    end
  end
end
