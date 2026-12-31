# typed: strict
# frozen_string_literal: true

require "test_bot/shorter_prefix"

module Homebrew
  module TestBot
    class Formulae
      sig { params(formula: Formula).void }
      def cleanup_bottle_etc_var(formula)
        # Restore bottled `etc`/`var` through `Formula#install_etc_var`, keeping
        # test-bot cleanup aligned with `InstallRenamed` config handling.
        formula.install_etc_var
      end

      private

      sig { params(formula: Formula, new_formula: T.nilable(T::Boolean), args: Homebrew::Cmd::TestBotCmd::Args).void }
      def bottle_reinstall_formula(formula, new_formula, args:)
        root_url = args.root_url

        # GitHub Releases url
        root_url ||= if (tap = self.tap) && !tap.core_tap? && !args.test_default_formula?
          "#{tap.default_remote}/releases/download/#{formula.name}-#{formula.pkg_version}"
        end

        setup_bottle_sudo_purge!(args:)

        bottle_args = ["--verbose", "--json", formula.full_name]
        bottle_args << "--keep-old" if args.keep_old? && !new_formula
        bottle_args << "--skip-relocation" if args.skip_relocation?
        bottle_args << "--force-core-tap" if args.test_default_formula?
        bottle_args << "--root-url=#{root_url}" if root_url
        bottle_args << "--only-json-tab" if args.only_json_tab?

        verify_local_bottles
        test "brew", "bottle", *bottle_args
        bottle_step = steps.fetch(-1)
        bottle_output = bottle_step.output

        if !bottle_step.passed? || bottle_output.blank?
          failed formula.full_name, "bottling failed" unless args.dry_run?
          return
        end

        @bottle_filename = Pathname.new(
          bottle_output.gsub(%r{.*(\./\S+#{HOMEBREW_BOTTLES_EXTNAME_REGEX}).*}om, '\1'),
        )
        @bottle_json_filename = Pathname.new(
          @bottle_filename.to_s.gsub(/\.(?:\d+\.)?tar\.gz$/, ".json"),
        )

        @bottle_checksums[@bottle_filename.realpath] = @bottle_filename.sha256
        @bottle_checksums[@bottle_json_filename.realpath] = @bottle_json_filename.sha256

        if verify_shorter_prefix?(args)
          # Keep published bottles compatible with clients predating Homebrew/brew#25276.
          trial = ShorterPrefix.new(formula, @bottle_filename, @bottle_json_filename)
          trial.verify(@bottle_checksums, mark_bottle: args.test_default_formula?)
        end

        @bottle_output_path.write(bottle_step.output, mode: "a")

        merge_bottle_and_uninstall(formula, new_formula, args)

        test "brew", "install", "--only-dependencies", @bottle_filename.to_s
        test "brew", "install", @bottle_filename.to_s
      end

      sig { params(formula: Formula, new_formula: T.nilable(T::Boolean), args: Homebrew::Cmd::TestBotCmd::Args).void }
      def merge_bottle_and_uninstall(formula, new_formula, args)
        bottle_merge_args =
          ["--merge", "--write", "--no-commit", "--no-all-checks", @bottle_json_filename.to_s]
        bottle_merge_args << "--keep-old" if args.keep_old? && !new_formula

        test "brew", "bottle", *bottle_merge_args
        annotate_missing_all_bottle(formula) if steps.fetch(-1).passed?
        test "brew", "uninstall", "--formula", "--force", "--ignore-dependencies", formula.full_name

        @testing_formulae.delete(formula.name)

        return if @unchanged_build_dependencies.empty?

        test "brew", "uninstall", "--formulae", "--force", "--ignore-dependencies", *@unchanged_build_dependencies
        @unchanged_dependencies -= @unchanged_build_dependencies
      end

      sig { params(formula: Formula, args: Homebrew::Cmd::TestBotCmd::Args).returns(T::Boolean) }
      def build_bottle?(formula, args:)
        # Build and runtime dependencies must be bottled on the current OS,
        # but accept an older compatible bottle for test dependencies.
        return false if formula.deps.any? do |dep|
          !bottled_or_built?(
            dep.to_formula,
            @built_formulae - @skipped_or_failed_formulae,
            no_older_versions: !dep.test?,
          )
        end

        !args.build_from_source?
      end

      sig { params(args: Homebrew::Cmd::TestBotCmd::Args).void }
      def setup_bottle_sudo_purge!(args:); end

      sig { params(artifacts: T::Array[Pathname], destination: Pathname).void }
      def relocate_bottle_artifacts(artifacts, destination)
        artifacts = artifacts.map(&:realpath)
        destination.install artifacts
        artifacts.each do |old_location|
          new_location = (destination/old_location.basename).realpath
          @bottle_checksums[new_location] = @bottle_checksums.fetch(old_location)
          @bottle_checksums.delete(old_location)
        end
      end
    end
  end
end
