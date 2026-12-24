# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class BumpCaskPr
      sig { params(cask: Cask::Cask, new_version: BumpVersionParser).void }
      def check_throttle(cask, new_version:)
        return unless cask.tap

        throttle_rate = cask.livecheck.throttle
        throttle_days = cask.livecheck.throttle_days
        return if throttle_rate.nil? && throttle_days.nil?

        version = new_version.arm || new_version.intel ||
                  new_version.linux_arm || new_version.linux_intel ||
                  new_version.general
        return unless version.is_a?(Cask::DSL::Version)

        return if Livecheck.throttle_allows_bump?(cask, version.to_s, throttle_rate:, throttle_days:)

        throttle_items = []
        throttle_items << "#{throttle_rate} releases on multiples of #{throttle_rate}" if throttle_rate
        throttle_items << "#{throttle_days} #{Utils.pluralize("day", throttle_days)}" if throttle_days

        odie "#{cask.token} should only be updated every #{throttle_items.join(" or ")}"
      end

      private

      sig { params(cask: Cask::Cask, new_version: BumpVersionParser).void }
      def check_pull_requests(cask, new_version:)
        tap = cask.tap
        raise "unexpected nil cask.tap" unless tap

        tap_remote_repo = tap.remote_repository
        odie "#{tap.name} tap does not have a remote repository!" unless tap_remote_repo

        sourcefile_path = cask.sourcefile_path
        raise "unexpected nil cask.sourcefile_path" unless sourcefile_path

        file = sourcefile_path.relative_path_from(tap.path).to_s
        quiet = args.quiet?
        official_tap = tap.official?
        GitHub.check_for_duplicate_pull_requests(cask.token, tap_remote_repo,
                                                 state: "open", file:, quiet:, official_tap:)

        # if we haven't already found open requests, try for an exact match across all pull requests
        new_version.instance_variables.each do |version_type|
          version_type_version = new_version.instance_variable_get(version_type)
          next if version_type_version.blank?

          version = shortened_version(version_type_version, cask:)
          GitHub.check_for_duplicate_pull_requests(cask.token, tap_remote_repo, version:,
                                                   file:, quiet:, official_tap:)
        end
      end

      # Corrects what `--fix` can for `min_os`, which `run_cask_audit` excepts.
      sig { params(cask: Cask::Cask).void }
      def run_cask_audit_fix(cask)
        return if args.no_audit?

        audit_args = ["audit", "--cask", "--online", "--fix", "--skip-style", "--only=min_os", cask.full_name]

        if args.dry_run?
          ohai "brew #{audit_args.join(" ")}"
          return
        end

        system HOMEBREW_BREW_FILE.to_s, *audit_args
      end

      sig { params(cask: Cask::Cask, old_contents: String, audit_exceptions: T::Array[String]).void }
      def run_cask_audit(cask, old_contents, audit_exceptions = [])
        audit_args = ["audit", "--cask", "--online", "--fix", cask.full_name,
                      "--except=#{audit_exceptions.join(",")}"]

        if args.dry_run?
          if args.no_audit?
            ohai "Skipping `brew audit`"
          else
            ohai "brew #{audit_args.join(" ")}"
          end
          return
        end
        failed_audit = false
        if args.no_audit?
          ohai "Skipping `brew audit`"
        else
          # Corrected problems don't fail the audit or stop the pull request.
          system HOMEBREW_BREW_FILE.to_s, *audit_args
          failed_audit = !$CHILD_STATUS.success?
        end
        return unless failed_audit

        sourcefile_path = cask.sourcefile_path
        raise "unexpected nil cask.sourcefile_path" unless sourcefile_path

        sourcefile_path.atomic_write(old_contents)
        odie "`brew audit` failed!"
      end

      sig { params(cask: Cask::Cask, old_contents: String).void }
      def run_cask_style(cask, old_contents)
        sourcefile_path = cask.sourcefile_path
        raise "unexpected nil cask.sourcefile_path" unless sourcefile_path

        if args.dry_run?
          if args.no_style?
            ohai "Skipping `brew style --fix`"
          else
            ohai "brew style --fix #{sourcefile_path.basename}"
          end
          return
        end
        failed_style = false
        if args.no_style?
          ohai "Skipping `brew style --fix`"
        else
          system HOMEBREW_BREW_FILE.to_s, "style", "--fix", sourcefile_path.to_s
          failed_style = !$CHILD_STATUS.success?
        end
        return unless failed_style

        sourcefile_path.atomic_write(old_contents)
        odie "`brew style --fix` failed!"
      end
    end
  end
end
