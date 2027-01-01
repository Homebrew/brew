# typed: strict
# frozen_string_literal: true

require "api/env"
require "test_bot/test"

module Homebrew
  module TestBot
    class PackagesDetect < Test
      # Use dependency-free formulae hosted on GitHub to cover a library, an
      # `:all` bottle and a pinned bottle with a test that loads installed modules.
      DEFAULT_TEST_FORMULAE = %w[termbox bats-core chibi-scheme].freeze

      sig { returns(T::Array[String]) }
      attr_reader :testing_formulae, :added_formulae, :deleted_formulae, :testing_casks, :added_casks, :deleted_casks

      sig {
        params(
          argument:  String,
          tap:       T.nilable(Tap),
          git:       String,
          dry_run:   T::Boolean,
          fail_fast: T::Boolean,
          verbose:   T::Boolean,
        ).void
      }
      def initialize(argument, tap:, git:, dry_run:, fail_fast:, verbose:)
        super(tap:, git:, dry_run:, fail_fast:, verbose:)

        @testing_casks = T.let([], T::Array[String])
        @added_casks = T.let([], T::Array[String])
        @deleted_casks = T.let([], T::Array[String])
        @argument = argument
        @added_formulae = T.let([], T::Array[String])
        @deleted_formulae = T.let([], T::Array[String])
        @formulae_to_fetch = T.let([], T::Array[String])
        @testing_formulae = T.let([], T::Array[String])
      end

      sig { params(args: Homebrew::Cmd::TestBotCmd::Args).void }
      def run!(args:)
        name = @argument
        if name == "HEAD"
          raise UsageError, "Please specify a cask or a tap with --tap." if args.only_casks? && !tap

          detect_packages!(args:)
        elsif args.only_casks?
          name = "#{@tap.name}/#{name}" if @tap && name.exclude?("/")
          @testing_casks = [name]
        else
          only = :formula if args.only_formulae?
          package = CLI::NamedArgs.new(name, parent: args, without_api: true).to_formulae_and_casks(only:).fetch(0)
          case package
          when Formula
            if package.tap&.core_tap?
              ENV["HOMEBREW_NO_INSTALL_FROM_API"] = "1"
              CoreTap.instance.ensure_installed!
            end
            @testing_formulae = [package.full_name]
            @testing_formulae |= DEFAULT_TEST_FORMULAE if args.test_default_formula?
          when Cask::Cask
            @testing_casks = [package.full_name]
          end
        end

        return unless GitHub::Actions.env_set?

        File.open(ENV.fetch("GITHUB_OUTPUT"), "a") do |f|
          f.puts "testing_casks=#{@testing_casks.join(",")}"
          f.puts "added_casks=#{@added_casks.join(",")}"
          f.puts "deleted_casks=#{@deleted_casks.join(",")}"
          f.puts "testing_formulae=#{@testing_formulae.join(",")}"
          f.puts "added_formulae=#{@added_formulae.join(",")}"
          f.puts "deleted_formulae=#{@deleted_formulae.join(",")}"
          f.puts "formulae_to_fetch=#{@formulae_to_fetch.join(",")}"
        end
      end

      sig { returns([T.nilable(String), String, String, String]) }
      def revision_range
        origin_ref = "origin/HEAD"

        github_repository = ENV.fetch("GITHUB_REPOSITORY", nil)
        github_ref = ENV.fetch("GITHUB_REF", nil)

        url = pull_request_checks_url(github_repository, github_ref)

        github_sha = ENV.fetch("GITHUB_SHA", nil)
        if github_repository.blank? || github_sha.blank? || github_ref.blank?
          github_actions = GitHub::Actions.env_set?
          if github_actions || ENV["CI"]
            missing = %w[GITHUB_REPOSITORY GITHUB_SHA GITHUB_REF].select { |key| ENV[key].blank? }
            docker_flags = missing.map { |key| "--env #{key}" }.join(" ")
            if github_actions
              odie <<~EOS
                Missing GitHub Actions environment variables: #{missing.join(", ")}
                If running in a container, pass them through to it:
                  docker run #{docker_flags}
              EOS
            else
              onoe <<~EOS
                Unknown CI provider.
                If this is GitHub Actions in a container, pass its variables through to it:
                  docker run #{docker_flags}
              EOS
            end
          elsif @tap
            origin_ref, diff_start_sha1 = local_revision_base(@tap)
            diff_end_sha1 = current_sha1
          end
        elsif (tap = self.tap.presence) && tap.full_name.casecmp?(github_repository)
          origin_ref, diff_start_sha1 = github_revision_base(tap, github_ref, github_sha)
          diff_end_sha1 = github_sha
        end

        [url, origin_ref, *resolve_revision_range(origin_ref, diff_start_sha1, diff_end_sha1)]
      end

      # Returns the added, modified and deleted package names in a Git revision range.
      sig {
        params(tap: Tap, revisions: String, check_cask_paths: T::Boolean)
          .returns(T::Hash[Symbol, [T::Array[String], T::Array[String], T::Array[String]]])
      }
      def self.changed_packages(tap, revisions, check_cask_paths: false)
        changes = Utils.safe_popen_read(
          Utils::Git.git, "-C", tap.path, "diff", "--no-renames", "--name-status", "-z", "--diff-filter=AMD",
          revisions, "--", "*.rb", "*.jsonc"
        )
        packages = T.let({ formula: {}, cask: {} }, T::Hash[Symbol, T::Hash[String, T::Array[String]]])
        misplaced = []
        changes.split("\0").each_slice(2) do |entry|
          status = entry.fetch(0)
          file = entry.fetch(1)
          # `GITHUB_OUTPUT` and workflow commands are line-based.
          raise "Invalid file name: #{file.inspect}" if file.match?(/[[:cntrl:]]/)

          if tap.cask_file?(file)
            by_status = packages.fetch(:cask)
          elsif check_cask_paths && misplaced_cask?(file, status)
            misplaced << file
            next
          elsif tap.formula_file?(file)
            by_status = packages.fetch(:formula)
          else
            next
          end

          name = tap.formula_file_to_name(Pathname(file))
          # Package lists in `GITHUB_OUTPUT` are comma-separated.
          raise "Invalid package name: #{name.inspect}" if status != "D" && name.include?(",")

          (by_status[status] ||= []) << name
        end

        if misplaced.any?
          misplaced.each do |file|
            puts "::error file=#{GitHub::Actions.escape_property(file)}::File is in wrong directory."
          end
          raise "Found Ruby files in wrong directory:\n#{misplaced.join("\n")}"
        end

        # Moving a package between subdirectories changes its path but keeps its name.
        packages.transform_values do |by_status|
          added = by_status.fetch("A", [])
          deleted = by_status.fetch("D", [])
          [added - deleted, by_status.fetch("M", []) | (added & deleted), deleted - added]
        end
      end

      sig { params(file: String, status: String).returns(T::Boolean) }
      private_class_method def self.misplaced_cask?(file, status)
        file.end_with?(".rb") && status != "D" && !file.start_with?("cmd/", ".github/actions/")
      end

      private

      sig { params(args: Homebrew::Cmd::TestBotCmd::Args, diff_end_sha1: String, diff_start_sha1: String).void }
      def report_empty_changes(args, diff_end_sha1, diff_start_sha1)
        if @testing_formulae.blank? && @testing_casks.blank? && !args.only_casks? &&
           @deleted_formulae.blank? && !args.only_packages_detect? &&
           diff_start_sha1 == diff_end_sha1 &&
           (ENV["GITHUB_EVENT_NAME"] != "push")
          raise UsageError, "Did not find any formulae or commits to test!"
        end
      end

      sig {
        params(origin_ref: String, diff_start_sha1: T.nilable(String), diff_end_sha1: T.nilable(String))
          .returns([String, String])
      }
      def resolve_revision_range(origin_ref, diff_start_sha1, diff_end_sha1)
        if diff_start_sha1.present? && diff_end_sha1.present?
          merge_base_sha1 =
            Utils.safe_popen_read(git, "-C", repository, "merge-base",
                                  diff_start_sha1, diff_end_sha1).strip
          diff_start_sha1 = merge_base_sha1 if merge_base_sha1.present?
        elsif origin_ref == "HEAD"
          # A newly created tap can have a single commit and no remote.
          diff_start_sha1 = Utils.safe_popen_read(git, "-C", repository, "hash-object", "-t", "tree", File::NULL).chomp
        end

        diff_start_sha1 = current_sha1 if diff_start_sha1.blank?
        diff_end_sha1 = current_sha1 if diff_end_sha1.blank?

        [diff_start_sha1, diff_end_sha1]
      end

      sig { params(tap: Tap).returns([String, String]) }
      def local_revision_base(tap)
        return ["HEAD", rev_parse("HEAD^")] unless tap.git_repository.origin_branch_name

        ["origin/HEAD", rev_parse("origin/HEAD")]
      end

      sig { params(github_repository: T.nilable(String), github_ref: T.nilable(String)).returns(T.nilable(String)) }
      def pull_request_checks_url(github_repository, github_ref)
        return if github_ref.blank? || github_repository.blank?

        if (match = github_ref.match(%r{refs/pull/(\d+)/merge}))
          "https://github.com/#{github_repository}/pull/#{match[1]}/checks"
        end
      end

      sig { params(tap: Tap, github_ref: String, github_sha: String).returns([String, String]) }
      def github_revision_base(tap, github_ref, github_sha)
        # Use GitHub Actions variables for pull request jobs.
        if (base_ref = ENV.fetch("GITHUB_BASE_REF", nil)).present?
          unless tap.official?
            test git.to_s, "-C", repository.to_s, "fetch",
                 "origin", "+refs/heads/#{base_ref}"
          end
          origin_ref = "origin/#{base_ref}"
          diff_start_sha1 = rev_parse(origin_ref)
        # Use GitHub Actions variables for merge group jobs.
        elsif ENV.fetch("GITHUB_EVENT_NAME", nil) == "merge_group"
          origin_ref = "origin/HEAD"
          origin_ref = "origin/main" if rev_parse(origin_ref).blank?
          diff_start_sha1 = rev_parse(origin_ref)
          raise UsageError, "Cannot resolve merge group base #{origin_ref}." if diff_start_sha1.blank?
        # Use GitHub Actions variables for branch jobs.
        else
          test git.to_s, "-C", repository.to_s, "fetch", "origin", "+#{github_ref}" unless tap.official?
          origin_ref = "origin/#{github_ref.gsub(%r{^refs/heads/}, "")}"
          diff_start_sha1 = github_sha
        end
        [origin_ref, diff_start_sha1]
      end

      sig { params(args: Homebrew::Cmd::TestBotCmd::Args).void }
      def detect_packages!(args:)
        test_header(:PackagesDetect, method: :detect_packages!)

        url, origin_ref, diff_start_sha1, diff_end_sha1 = revision_range

        print_revisions(url, origin_ref, diff_start_sha1, diff_end_sha1, dry_run: args.dry_run?)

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

        modified_formulae = select_test_formulae!(modified_formulae, args)

        # TODO: Remove `GITHUB_EVENT_NAME` check when package detection
        #       is fixed for branch jobs.
        report_empty_changes(args, diff_end_sha1, diff_start_sha1)

        # Remove all duplicates.
        @testing_formulae.uniq!

        @formulae_to_fetch = formulae_needing_fetch(diff_start_sha1, diff_end_sha1)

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

      sig {
        params(url: T.nilable(String), origin_ref: String, diff_start_sha1: String, diff_end_sha1: String,
               dry_run: T::Boolean).void
      }
      def print_revisions(url, origin_ref, diff_start_sha1, diff_end_sha1, dry_run:)
        if (tap = self.tap.presence)
          tap_origin_ref_revision_args =
            [git, "-C", tap.path.to_s, "log", "-1", "--format=%h (%s)", origin_ref]
          tap_origin_ref_revision = if dry_run
            # May fail on dry run as we've not fetched.
            Utils.popen_read(*tap_origin_ref_revision_args)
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
      end

      sig {
        params(modified_formulae: T::Array[String], args: Homebrew::Cmd::TestBotCmd::Args)
          .returns(T::Array[String])
      }
      def select_test_formulae!(modified_formulae, args)
        portable = /\Aportable-/
        if args.test_default_formula?
          @added_formulae = @added_formulae.grep_v(portable)
          modified_formulae = modified_formulae.grep_v(portable) + DEFAULT_TEST_FORMULAE
        elsif @added_formulae.present? && @added_formulae.all?(portable)
          @added_formulae = ["portable-ruby"]
        elsif modified_formulae.present? && modified_formulae.all?(portable)
          modified_formulae = ["portable-ruby"]
        elsif modified_formulae.any?(portable) &&
              !(ENV["GITHUB_EVENT_NAME"] == "merge_group" && args.only_packages_detect?)
          odie "Portable Ruby (and related formulae) cannot be tested in the same job as other formulae!"
        end

        @testing_formulae += @added_formulae + modified_formulae
        modified_formulae
      end

      sig { params(ref: String).returns(String) }
      def rev_parse(ref)
        Utils.popen_read(git, "-C", repository, "rev-parse", "--verify", "--quiet", ref).strip
      end

      sig { returns(String) }
      def current_sha1
        rev_parse("HEAD")
      end

      sig { params(base: String, head: String).returns(T::Array[String]) }
      def formulae_needing_fetch(base, head)
        # Merge queues only need to fetch new or changed bottles.
        return [] if @testing_formulae.empty? || base == head || ENV["GITHUB_EVENT_NAME"] != "merge_group"

        paths = changed_formula_paths(tap || CoreTap.instance, base, head)
        @testing_formulae.reject do |name|
          next false unless (path = paths[name])

          old = begin
            Formulary.with_context(metadata_only: true) { formula_at_revision(path, base) }
          rescue ArgumentError, FormulaUnreadableErrorModule
            # Fetch if the static reader cannot prove the bottles are unchanged.
            next false
          end
          current = current_formula(name, :stable)
          old.pkg_version == current.pkg_version && old.bottle_specification == current.bottle_specification
        end
      end
    end
  end
end
