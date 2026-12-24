# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class BumpFormulaPr
      sig { params(formula: Formula, new_version: String).void }
      def check_throttle(formula, new_version)
        tap = formula.tap
        return if tap.nil?

        throttle_rate = formula.livecheck.throttle
        throttle_days = formula.livecheck.throttle_days
        return if throttle_rate.nil? && throttle_days.nil?

        return if Livecheck.throttle_allows_bump?(
          formula,
          new_version,
          throttle_rate: throttle_rate,
          throttle_days: throttle_days,
        )

        throttle_items = []
        throttle_items << "#{throttle_rate} releases on multiples of #{throttle_rate}" if throttle_rate
        throttle_items << "#{throttle_days} #{Utils.pluralize("day", throttle_days)}" if throttle_days

        odie "#{formula} should only be updated every #{throttle_items.join(" or ")}"
      end

      private

      sig {
        params(formula: Formula, alias_rename: T.nilable(T::Array[Pathname]), undo: T::Array[T.proc.void],
               skip_synced_versions: T::Boolean).returns(T::Boolean)
      }
      def run_audit(formula, alias_rename, undo:, skip_synced_versions: false)
        audit_args = ["--formula"]
        audit_args << "--strict" if args.strict?
        audit_args << "--online" if args.online?
        audit_args << "--except=synced_versions_formulae" if skip_synced_versions
        if args.dry_run?
          if args.no_audit?
            ohai "Skipping `brew audit`"
          elsif audit_args.present?
            ohai "brew audit #{audit_args.join(" ")} #{formula.path.basename}"
          else
            ohai "brew audit #{formula.path.basename}"
          end
          return false
        end
        if alias_rename && (source = alias_rename.first) && (destination = alias_rename.last)
          odie "Alias #{destination.basename} already exists." if destination.exist? || destination.symlink?

          FileUtils.mv source, destination
          undo << -> { FileUtils.mv destination, source }
        end
        failed_audit = false
        if args.no_audit?
          ohai "Skipping `brew audit`"
        elsif audit_args.present?
          system HOMEBREW_BREW_FILE.to_s, "audit", *audit_args, formula.full_name
          failed_audit = !$CHILD_STATUS.success?
        else
          system HOMEBREW_BREW_FILE.to_s, "audit", formula.full_name
          failed_audit = !$CHILD_STATUS.success?
        end
        failed_audit
      end
    end
  end
end
