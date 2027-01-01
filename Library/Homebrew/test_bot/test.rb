# typed: strict
# frozen_string_literal: true

require "cask/ci/runner_matrix"
require "utils/analytics"
require "utils/output"

module Homebrew
  module TestBot
    class Test
      include Utils::Output::Mixin

      sig { returns(T::Array[Step]) }
      def failed_steps
        @steps.select(&:failed?)
      end

      sig { returns(T::Array[Step]) }
      def ignored_steps
        @steps.select(&:ignored?)
      end

      sig { returns(T::Array[Step]) }
      attr_reader :steps

      sig {
        params(
          arguments:        T.any(String, Pathname),
          named_args:       T.nilable(T.any(String, T::Array[String])),
          env:              T::Hash[String, T.nilable(T.any(String, T::Boolean, PATH))],
          verbose:          T::Boolean,
          ignore_failures:  T::Boolean,
          report_analytics: T::Boolean,
          dry_run:          T::Boolean,
          stdout_only:      T::Boolean,
          block:            T.nilable(T.proc.void),
        ).returns(Step)
      }
      def test(*arguments, named_args: nil, env: {}, verbose: @verbose, ignore_failures: false,
               report_analytics: false, dry_run: @dry_run, stdout_only: false, &block)
        step = Step.new(
          arguments.map(&:to_s),
          named_args:,
          env:,
          verbose:,
          ignore_failures:,
          repository:      @repository,
        )
        @steps << step
        step.run(dry_run:, fail_fast: @fail_fast, stdout_only:, &block)

        if ENV["HOMEBREW_TEST_BOT_ANALYTICS"].present? && report_analytics
          ::Utils::Analytics.report_test_bot_test(step.command_short, step.passed?)
        end

        step
      end

      sig {
        params(
          tap:       T.nilable(Tap),
          git:       T.nilable(String),
          dry_run:   T::Boolean,
          fail_fast: T::Boolean,
          verbose:   T::Boolean,
        ).void
      }
      def initialize(tap: nil, git: nil, dry_run: false, fail_fast: false, verbose: false)
        @tap = tap
        @git = git
        @dry_run = dry_run
        @fail_fast = fail_fast
        @verbose = verbose

        @pull_request_labels = T.let(nil, T.nilable(T::Array[String]))
        @steps = T.let([], T::Array[Step])

        tap_path = @tap ? @tap.path : CoreTap.instance.path
        @repository = T.let(tap_path, Pathname)
      end

      protected

      sig { params(args: Homebrew::Cmd::TestBotCmd::Args).returns(T::Boolean) }
      def cleanup?(args)
        Homebrew::TestBot.cleanup?(args)
      end

      sig { params(args: Homebrew::Cmd::TestBotCmd::Args).returns(T::Boolean) }
      def local?(args)
        Homebrew::TestBot.local?(args)
      end

      sig { returns(T.nilable(T::Hash[String, T.untyped])) }
      def github_event_payload
        return if (github_event_path = ENV.fetch("GITHUB_EVENT_PATH", nil)).blank?

        JSON.parse(File.read(github_event_path))
      end

      # Reruns can have newer labels than the event payload.
      sig { params(owner: String, repo: String, number: Integer).returns(T::Array[String]) }
      def pull_request_labels(owner, repo, number)
        @pull_request_labels ||= GitHub.pull_request_labels(owner, repo, number)
      end

      sig { params(args: Homebrew::Cmd::TestBotCmd::Args).returns(T::Boolean) }
      def verify_shorter_prefix?(args)
        return false if args.skip_relocation? || args.build_from_source? || Homebrew::EnvConfig.no_relocate_build_prefix?
        return true if args.test_default_formula?

        core = CoreTap.instance
        return false if ENV["GITHUB_REPOSITORY"] != core.full_name

        case ENV.fetch("GITHUB_EVENT_NAME", nil)
        when "pull_request"
          number = github_event_payload&.dig("pull_request", "number")
          return false unless number

          # Keep in sync with homebrew/core's publish-commit-bottles.yml.
          labels = pull_request_labels(core.user, core.full_repository, number)
          !labels.intersect?(%w[CI-syntax-only CI-no-bottles CI-published-bottle-commits])
        when "workflow_dispatch"
          github_event_payload&.dig("inputs", "upload") == "true"
        else
          false
        end
      rescue GitHub::API::Error => e
        opoo "Skipping shorter-prefix verification: #{e.message}"
        false
      end

      private

      sig { params(type: Symbol, name: String, args: Homebrew::Cmd::TestBotCmd::Args).returns(Step) }
      def fetch(type, name, args:)
        command = ["brew", "fetch", "--#{type}", "--retry", name]
        command.push("--test", "--build-bottle") if type == :formula
        command << "--force" if cleanup?(args)
        test(*command)
      end

      sig {
        params(type: Symbol, name: String, args: Homebrew::Cmd::TestBotCmd::Args, new_package: T::Boolean,
               online: T::Boolean).returns(T::Array[String])
      }
      def audit_command(type, name, args:, new_package:, online: !args.skip_online_checks?)
        command = ["brew", "audit", "--#{type}", name]
        command << "--online" if online
        exceptions = args.except.to_a.dup
        if new_package
          if !args.skip_new? && !args.skip_online_checks?
            command << "--new"
          elsif !args.skip_new_strict?
            command << "--strict"
          end
        elsif type == :formula
          command << "--git" << "--skip-style"
          exceptions << "unconfirmed_checksum_change" if args.skip_checksum_only_audit?
          exceptions << "stable_version" if args.skip_stable_version_audit?
          exceptions << "revision" if args.skip_revision_audit?
        end
        exceptions.concat(Cask::CI::RunnerMatrix::LIVECHECK_AUDITS) if type == :cask && args.skip_livecheck?
        command << "--except=#{exceptions.uniq.join(",")}" if exceptions.present?
        command
      end

      sig { returns(T.nilable(Tap)) }
      attr_reader :tap

      sig { returns(T.nilable(String)) }
      attr_reader :git

      sig { returns(Pathname) }
      attr_reader :repository

      # Keep the old path when a package moves or changes format.
      sig { params(tap: Tap, base: String, head: String).returns(T::Hash[String, Pathname]) }
      def changed_formula_paths(tap, base, head)
        Utils.safe_popen_read(
          git.to_s, "-C", repository, "diff", "--no-ext-diff", "--no-renames", "--name-only", "--diff-filter=MD",
          "-z", base, head
        ).split("\0").select { |path| tap.formula_file?(path) }.to_h do |path|
          [tap.formula_file_to_name(repository/path), repository/path]
        end
      end

      sig { params(name: String, spec: Symbol).returns(Formula) }
      def current_formula(name, spec)
        Formulary.with_context(metadata_only: true) { Formulary.factory(name, spec) }
      rescue FormulaUnreadableErrorModule
        # Only the current, trusted formula may use the normal test-bot loader.
        raise if Context.current.metadata_only? || Homebrew::EnvConfig.disable_load_formula?

        Formulary.factory(name, spec)
      end

      sig { params(path: Pathname, revision: String, spec: Symbol).returns(Formula) }
      def formula_at_revision(path, revision, spec: :stable)
        contents = Utils.safe_popen_read(git.to_s, "-C", repository, "show",
                                         "#{revision}:#{path.relative_path_from(repository)}")
        Formulary.from_contents(path.stem, path, contents, spec)
      end

      sig { params(klass: Symbol, method: T.nilable(T.any(String, Symbol))).void }
      def test_header(klass, method: "run!")
        puts
        puts Formatter.headline("Running #{klass}##{method}", color: :magenta)
      end

      sig { params(text: String).void }
      def info_header(text)
        puts Formatter.headline(text, color: :cyan)
      end
    end
  end
end
