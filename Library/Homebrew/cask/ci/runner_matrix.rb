# typed: strict
# frozen_string_literal: true

require "utils/github/actions"
require "utils/github/api"
require "utils/output"
require "cask/ci/runner_matrix/selection"

module Cask
  module CI
    # Selects GitHub Actions runners and test-bot options for each changed cask.
    module RunnerMatrix
      extend ::Utils::Output::Mixin

      Runner = T.type_alias { T::Hash[Symbol, T.any(Symbol, String)] }
      MAX_JOBS = 256
      LIVECHECK_AUDITS = %w[hosting_with_livecheck livecheck_https_availability livecheck_version min_os].freeze

      # Weight for each arch must add up to 1.0.
      MACOS_RUNNERS = T.let({
        { symbol: :sequoia,     name: "macos-15", arch: :arm } => 0.0,
        { symbol: :tahoe,       name: "macos-26", arch: :arm } => 0.0,
        { symbol: :golden_gate, name: "xcode-27", arch: :arm } => 1.0,
      }.freeze, T::Hash[Runner, Float])
      LINUX_RUNNERS = T.let({
        { symbol: :linux, name: "ubuntu-latest", arch: :intel }       => 1.0,
        { symbol: :linux, name: OS::LINUX_CI_ARM_RUNNER, arch: :arm } => 1.0,
      }.freeze, T::Hash[Runner, Float])
      RUNNERS = T.let(MACOS_RUNNERS.merge(LINUX_RUNNERS).freeze, T::Hash[Runner, Float])

      sig { params(pr_url: T.nilable(String)).returns(T::Array[String]) }
      def self.labels(pr_url)
        return [] unless pr_url

        GitHub::API.open_rest(pr_url).fetch("labels").map { |label| label.fetch("name") }
      end

      sig { params(count: Integer).void }
      def self.check_size!(count)
        odie "Maximum job matrix size exceeded: #{count}/#{MAX_JOBS}" if count > MAX_JOBS
      end

      sig {
        params(default_tap: Tap, cask_names: T::Array[String], added_casks: T::Array[String], labels: T::Array[String],
               skip_install: T::Boolean, new_cask: T::Boolean)
          .returns(T::Array[T::Hash[Symbol, T.any(String, T::Boolean, T::Array[String], T::Hash[Symbol, String])]])
      }
      def self.generate(default_tap, cask_names, added_casks:, labels:, skip_install:, new_cask:)
        require "cask/cask_loader"

        return [] if labels.include?("ci-syntax-only")

        check_size!(cask_names.size)
        skip_install ||= labels.include?("ci-skip-install")
        test_args = []
        test_args << "--skip-install" if skip_install
        test_args << "--skip-livecheck" if labels.include?("ci-skip-livecheck")
        audit_exceptions = {
          "ci-skip-homepage"         => %w[homepage_https_availability homepage_domain_age],
          "ci-skip-livecheck"        => LIVECHECK_AUDITS,
          "ci-skip-livecheck-min-os" => %w[min_os],
          "ci-skip-repository"       => %w[github_repository github_prerelease_version
                                           gitlab_repository gitlab_prerelease_version
                                           forgejo_repository forgejo_prerelease_version bitbucket_repository],
          "ci-skip-self-submission"  => %w[self_submission],
          "ci-skip-token"            => %w[token_valid token_bad_words token_conflicts],
        }.slice(*labels).values.flatten.uniq
        jobs = cask_names.flat_map do |name|
          tap_name, _, cask_token = name.rpartition("/")
          tap = tap_name.empty? ? default_tap : Tap.fetch(tap_name)
          path = CaskLoader.find_cask_in_tap(cask_token, tap).relative_path_from(tap.path)
          testing_cask = tap.core_cask_tap? ? cask_token : "#{tap.name}/#{cask_token}"

          added = new_cask || added_casks.include?("#{tap.name}/#{cask_token}") ||
                  (tap == default_tap && added_casks.include?(cask_token))

          cask = CaskLoader.from_tap_path(tap.path/path)

          runners = runners(cask:)
          if runners.empty?
            puts "::warning file=#{GitHub::Actions.escape_property(path.to_s)}::" \
                 "No CI runner supports this cask, so it will not be tested."
          end

          skip_sequoia_signing = skip_sequoia_signing?(cask, runners)
          runners.map do |runner|
            runner_audit_exceptions = audit_exceptions.dup
            runner_audit_exceptions << "signing" if skip_sequoia_signing && runner.fetch(:symbol) == :sequoia
            runner_audit_args = ["--online"]
            runner_audit_args << "--new" if added
            runner_audit_args << "--except" << runner_audit_exceptions.join(",") if runner_audit_exceptions.any?

            test_bot_args = ["--only-casks", ("--added-casks=#{testing_cask}" if added), *test_args].compact
            runner_audit_exceptions -= LIVECHECK_AUDITS if labels.include?("ci-skip-livecheck")
            test_bot_args << "--except=#{runner_audit_exceptions.join(",")}" if runner_audit_exceptions.any?

            {
              name:          "test #{cask_token} (#{runner.fetch(:name)}, #{runner.fetch(:arch)})",
              tap:           tap.name,
              testing_casks: testing_cask,
              added_casks:   added ? testing_cask : "",
              test_bot_args:,
              cask:          {
                token: cask_token,
                path:  "./#{path}",
              },
              audit_args:    runner_audit_args,
              fetch_args:    [],
              skip_install:,
              runner:        runner.fetch(:name),
              container:     if runner.fetch(:symbol) == :linux
                               {
                                 image:   "ghcr.io/homebrew/brew:main",
                                 options: "--user=linuxbrew",
                               }
              end,
            }.compact
          end
        end
        check_size!(jobs.size)
        jobs
      end

      sig { params(cask: Cask, runners: T::Array[Runner]).returns(T::Boolean) }
      def self.skip_sequoia_signing?(cask, runners)
        # `macos-15` intermittently fails `signing` on notarized artifacts that other
        # macOS runners accept, e.g. https://github.com/Homebrew/homebrew-cask/pull/294364,
        # so skip it there when another macOS runner audits the same URL.
        macos_urls = runners.reject { |runner| runner.fetch(:symbol) == :linux }.to_h do |runner|
          tag = ::Utils::Bottles::Tag.new(system: runner.fetch(:symbol).to_sym, arch: runner.fetch(:arch).to_sym)
          [runner.fetch(:symbol), cask.refresh_for_tag(tag) { cask.url.to_s }]
        end
        macos_urls.except(:sequoia).value?(macos_urls[:sequoia])
      end
      private_class_method :skip_sequoia_signing?
    end
  end
end
