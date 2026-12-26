# typed: strict
# frozen_string_literal: true

module Homebrew
  module TestBot
    class PackagesDetect
      private

      sig { params(args: Homebrew::Cmd::TestBotCmd::Args).void }
      def detect_packages!(args:)
        test_header(:PackagesDetect, method: :detect_packages!)

        url, origin_ref, diff_start_sha1, diff_end_sha1 = revision_range

        if (tap = self.tap.presence)
          tap_origin_ref_revision_args =
            [git, "-C", tap.path.to_s, "log", "-1", "--format=%h (%s)", origin_ref]
          tap_origin_ref_revision = if args.dry_run?
            # May fail on dry run as we've not fetched.
            Utils.popen_read(*tap_origin_ref_revision_args).strip
          else
            Utils.safe_popen_read(*tap_origin_ref_revision_args)
          end.strip
          tap_revision = Utils.safe_popen_read(
            git, "-C", tap.path.to_s,
            "log", "-1", "--format=%h (%s)"
          ).strip
        end

        display_url = url.presence || "(blank)"
        origin_revision = tap_origin_ref_revision.presence || "(blank)"
        display_revision = tap_revision.presence || "(blank)"
        start_revision = diff_start_sha1.presence || "(blank)"
        end_revision = diff_end_sha1.presence || "(blank)"
        puts <<-EOS
    url               #{display_url}
    tap #{origin_ref} #{origin_revision}
    HEAD              #{display_revision}
    diff_start_sha1   #{start_revision}
    diff_end_sha1     #{end_revision}
        EOS

        modified_formulae = []

        if diff_start_sha1 != diff_end_sha1 && (tap = self.tap.presence)
          packages = self.class.changed_packages(tap, "#{diff_start_sha1}..#{diff_end_sha1}",
                                                 check_cask_paths: tap.core_cask_tap?)
          @added_formulae, modified_formulae, @deleted_formulae = packages.fetch(:formula) unless args.only_casks?
          unless args.only_formulae?
            @added_casks, modified_casks, @deleted_casks = packages.fetch(:cask)
            @testing_casks = @added_casks | modified_casks
          end
        end

        if args.test_default_formula?
          @added_formulae.reject! { |formula| formula.start_with?("portable-") }
          modified_formulae.reject! { |formula| formula.start_with?("portable-") }
          # Build the default test formulae.
          modified_formulae += DEFAULT_TEST_FORMULAE
        elsif @added_formulae.present? &&
              @added_formulae.all? { |formula| formula.start_with?("portable-") }
          @added_formulae = ["portable-ruby"]
        elsif modified_formulae.present? &&
              modified_formulae.all? { |formula| formula.start_with?("portable-") }
          modified_formulae = ["portable-ruby"]
        elsif modified_formulae.any? { |formula| formula.start_with?("portable-") } &&
              !(ENV["GITHUB_EVENT_NAME"] == "merge_group" && args.only_packages_detect?)
          odie "Portable Ruby (and related formulae) cannot be tested in the same job as other formulae!"
        end

        @testing_formulae += @added_formulae + modified_formulae

        # TODO: Remove `GITHUB_EVENT_NAME` check when package detection
        #       is fixed for branch jobs.
        if @testing_formulae.blank? && @testing_casks.blank? && !args.only_casks? &&
           @deleted_formulae.blank? && !args.only_packages_detect? &&
           diff_start_sha1 == diff_end_sha1 &&
           (ENV["GITHUB_EVENT_NAME"] != "push")
          raise UsageError, "Did not find any formulae or commits to test!"
        end

        # Remove all duplicates.
        @testing_formulae.uniq!

        # We only need to do a fetch test on formulae that have had a change in the pkg version or bottle block.
        # These fetch tests only happen in merge queues.
        @formulae_to_fetch = if diff_start_sha1 == diff_end_sha1 || ENV["GITHUB_EVENT_NAME"] != "merge_group"
          []
        else
          require "formula_versions"

          @testing_formulae.reject do |formula_name|
            latest_formula = Formula[formula_name]

            # nil = formula not found, false = bottles changed, true = bottles not changed
            equal_bottles = FormulaVersions.new(latest_formula).formula_at_revision(diff_start_sha1) do |old_formula|
              old_formula.pkg_version == latest_formula.pkg_version &&
                old_formula.bottle_specification == latest_formula.bottle_specification
            end

            equal_bottles # only exclude the true case (bottles not changed)
          end
        end

        summary = {
          testing_formulae:  @testing_formulae,
          added_formulae:    @added_formulae,
          modified_formulae:,
          deleted_formulae:  @deleted_formulae,
          formulae_to_fetch: @formulae_to_fetch,
        }
        if args.only_packages_detect? || @testing_casks.present? || @deleted_casks.present?
          summary.merge!(testing_casks: @testing_casks, added_casks: @added_casks,
                         modified_casks: modified_casks.to_a, deleted_casks: @deleted_casks)
        end
        puts
        summary.each do |label, names|
          puts format("    %<label>-17s %<names>s", label:, names: names.join(" ").presence || "(none)")
        end
      end
    end
  end
end
