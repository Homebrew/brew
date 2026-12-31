# typed: strict
# frozen_string_literal: true

require "utils/browser"

require "abstract_command"
require "fileutils"
require "system_command"
require "test/support/helper/files"
require "utils/git"

module Homebrew
  module DevCmd
    class Tests < AbstractCommand
      include SystemCommand::Mixin

      cmd_args do
        description <<~EOS
          Run Homebrew's unit and integration tests. This also runs most of the tests for
          other operating systems by simulating them.
        EOS
        switch "--coverage",
               description: "Generate code coverage reports."
        switch "--generic",
               description: "Run only OS-agnostic tests."
        switch "--online",
               description: "Include tests that use the GitHub API and tests that use any of the taps for " \
                            "official external commands."
        switch "--debug",
               description: "Enable debugging using `ruby/debug`, or surface the standard `odebug` output."
        switch "--changed",
               description: "Only runs tests on files that were changed from the `main` branch."
        switch "--fail-fast",
               description: "Exit early on the first failing test."
        switch "--load-only",
               description: "Load each test file independently without running its examples."
        switch "--no-parallel",
               description: "Run tests serially."
        switch "--stackprof",
               description: "Use `stackprof` to profile tests."
        switch "--vernier",
               description: "Use `vernier` to profile tests."
        switch "--ruby-prof",
               description: "Use `ruby-prof` to profile tests."
        flag   "--only=",
               description: "Run only `<test_script>_spec.rb`. Appending `:<line_number>` will start at a " \
                            "specific line."
        flag   "--shard=",
               description: "Run only `<index>` of `<total>` test shards."
        flag   "--profile=",
               description: "Output the <n> slowest tests. When run without `--no-parallel` this will output " \
                            "the slowest tests for each parallel test process."
        flag   "--seed=",
               description: "Randomise tests with the specified <value> instead of a random seed."

        conflicts "--changed", "--only", "--shard"
        conflicts "--stackprof", "--vernier", "--ruby-prof"

        named_args :none
      end

      sig { override.void }
      def run
        # Given we might be testing various commands, we probably want everything (except sorbet-static)
        groups = Utils::GemSetup.valid_gem_groups - ["sorbet"]
        groups << "prof" if args.stackprof? || args.vernier? || args.ruby_prof?
        Utils::GemSetup.install_bundler_gems!(groups:)
        require "parallel_tests/rspec/runner"

        HOMEBREW_LIBRARY_PATH.cd do
          # Read the user's Git configuration before setup_environment! changes HOME.
          files = changed_test_files if args.changed?
          setup_environment!

          # Needs required here, after `setup_environment!`, so that
          # `HOMEBREW_TEST_GENERIC_OS` is set and `OS.linux?` and `OS.mac?` both
          # `return false`.
          require "extend/os/dev-cmd/tests"

          check_test_environment!
          run_specs(files)
        end
      end

      sig { params(files: T.nilable(T::Array[String])).void }
      def run_specs(files)
        files, parallel = spec_files(files)

        return opoo "No tests are directly associated with the changed files." if args.changed? && files.blank?

        log_dir, parallel_args = if ENV["CI"]
          ["tests", %w[--combine-stderr --serialize-stdout]]
        else
          [HOMEBREW_CACHE, %w[--nice]]
        end
        parallel_rspec_log_path = File.join(log_dir, runtime_log_name)
        worker_log_path = parallel_rspec_log_path

        # Generate seed ourselves and output later to avoid multiple different
        # seeds being output when running parallel tests.
        seed = args.seed || rand(0xFFFF).to_i

        ENV["HOMEBREW_DEBUG"] = "1" if args.debug? # Used in spec_helper.rb to require the "debug" gem.

        bundle_args = os_bundle_args(rspec_args(seed))
        simulated_files = simulated_os_files(files)
        files = os_files(files)
        if (shard = args.shard)
          files, worker_log_path = shard_files(files, shard, parallel_rspec_log_path)
        end
        if files.blank? && simulated_files.blank?
          message = "No tests are available to run on this operating system."
          raise UsageError, message unless args.changed?

          return opoo message
        end

        parallel_args += ["--runtime-log", File.file?(worker_log_path) ? worker_log_path : parallel_rspec_log_path]
        worker_log_path += ".partial" if args.only || args.changed? || args.fail_fast?
        ENV["PARALLEL_RSPEC_LOG_PATH"] = worker_log_path

        puts "Randomized with seed #{seed}"

        prof_input_filename, prof_filename = setup_profiler

        if args.load_only?
          # RSpec line selectors do not affect dry runs, and parallel_tests
          # only accepts file paths.
          files = files.map { |file| file.sub(/:\d+\z/, "") }.uniq
          parallel_args += ["--test-file-limit", "1"]
          parallel_args += ["-n", "1"] unless parallel
          parallel = true
        end

        run_parallel_specs(files, simulated_files, parallel_args:, bundle_args:, seed:) if parallel
        run_serial_specs(files, simulated_files, bundle_args:, seed:) unless parallel

        if args.stackprof?
          SystemCommand.safe_system "/bin/sh", "-c",
                                    "stackprof --d3-flamegraph #{prof_input_filename} > #{prof_filename}"
        end

        Utils::Browser.open prof_filename if prof_filename
      end

      sig { returns(T::Array[String]) }
      def setup_environment!
        # Cleanup any unwanted user configuration.
        allowed_test_env = %w[
          HOMEBREW_AVOID_NESTED_SANDBOXING
          HOMEBREW_GITHUB_API_TOKEN
          HOMEBREW_CACHE
          HOMEBREW_LOGS
          HOMEBREW_TEMP
        ]
        allowed_test_env << "HOMEBREW_USE_RUBY_FROM_PATH" if Homebrew::EnvConfig.developer?
        Homebrew::EnvConfig::ENVS.keys.map(&:to_s).each do |env|
          next if allowed_test_env.include?(env)

          ENV.delete(env)
        end

        # Keep in sync with `Library/Homebrew/brew.sh`.
        if ENV["HOMEBREW_TESTS_NO_SORBET_RUNTIME"]
          ENV.delete("HOMEBREW_SORBET_RUNTIME")
          ENV.delete("HOMEBREW_SORBET_RECURSIVE")
        else
          ENV["HOMEBREW_SORBET_RUNTIME"] = "1"
          ENV["HOMEBREW_SORBET_RECURSIVE"] = "1"
        end

        # Fetch JSON API files if needed.
        require "api"
        Homebrew::API.fetch_api_files!
        # Build the verified index once, before switching to the generic OS.
        Homebrew::API::Internal.fetch_packages_api! unless args.load_only?

        # Codespaces HOMEBREW_PREFIX and /tmp are mounted 755 which makes Ruby warn constantly.
        if (ENV["HOMEBREW_CODESPACES"] == "true") && (HOMEBREW_TEMP.to_s == "/tmp")
          # Need to keep this fairly short to avoid socket paths being too long in tests.
          homebrew_prefix_tmp = "/home/linuxbrew/tmp"
          ENV["HOMEBREW_TEMP"] = homebrew_prefix_tmp
          FileUtils.mkdir_p homebrew_prefix_tmp
          system "chmod", "-R", "g-w,o-w", HOMEBREW_PREFIX.to_s, homebrew_prefix_tmp
        end

        ENV["HOMEBREW_TESTS"] = "1"
        ENV.delete("HOMEBREW_ASK")
        ENV["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        ENV["HOMEBREW_NO_ANALYTICS_THIS_RUN"] = "1"
        # The fixtures' bottles have no attestation; the specs that verify one say so.
        ENV["HOMEBREW_NO_VERIFY_ATTESTATIONS"] = "1"
        ENV["HOMEBREW_TEST_GENERIC_OS"] = "1" if args.generic?
        ENV["HOMEBREW_TEST_ONLINE"] = "1" if args.online?

        ENV["USER"] ||= system_command!("id", args: ["-nu"]).stdout.chomp

        # Avoid local configuration messing with tests, e.g. git being configured
        # to use GPG to sign by default
        ENV["HOME"] = "#{HOMEBREW_LIBRARY_PATH}/test"
        # Keep generic tool caches (e.g. RuboCop) out of the sandboxed test home.
        ENV["XDG_CACHE_HOME"] = "#{HOMEBREW_CACHE}/tests"
        # Same for tool state, e.g. `mise` writes `.local/state/mise` under `$HOME`.
        ENV["XDG_STATE_HOME"] = "#{HOMEBREW_CACHE}/tests-state"
        # Sandbox the config home too, so the spec teardown can't delete the real `trust.json`.
        ENV["HOMEBREW_USER_CONFIG_HOME"] = "#{Dir.home}/.homebrew"

        # Print verbose output when requesting debug or verbose output.
        ENV["HOMEBREW_VERBOSE_TESTS"] = "1" if args.debug? || args.verbose?

        if args.coverage?
          # Only a run of every test can reach the minimum in `.simplecov`.
          partial_run = args.changed? || args.load_only? || args.only || args.shard
          ENV["HOMEBREW_TESTS_COVERAGE"] = partial_run ? "partial" : "full"
          FileUtils.rm_f "test/coverage/.resultset.json"
        end

        # Override author/committer as global settings might be invalid and thus
        # will cause silent failure during the setup of dummy Git repositories.
        %w[AUTHOR COMMITTER].each do |role|
          ENV["GIT_#{role}_NAME"] = "brew tests"
          ENV["GIT_#{role}_EMAIL"] = "brew-tests@localhost"
          ENV["GIT_#{role}_DATE"]  = "Sun Jan 22 19:59:13 2017 +0000"
        end
      end

      sig { void }
      def check_test_environment!; end

      sig { returns(T::Array[String]) }
      def changed_test_files
        changed_files = Utils::Git.changed_files(HOMEBREW_REPOSITORY)

        odebug "No files have been changed from the default branch." if changed_files.empty?
        return [] if changed_files.empty?

        changed_files.filter_map { |file| file[%r{Library/Homebrew/([\w/-]+).rb}, 1] }
                     .flat_map do |filestub|
          shared_context_tests = case filestub
          when "test/support/helper/spec/shared_context/integration_test"
            tests_tagged_with("integration_test")
          when "test/support/helper/spec/shared_context/homebrew_cask"
            tests_tagged_with("cask")
          else
            []
          end
          next shared_context_tests if shared_context_tests.present?

          if filestub.start_with?("test/")
            # Only run tests on *_spec.rb files in test/ folder
            filestub.end_with?("_spec") ? [Pathname("#{filestub}.rb")] : []
          else
            specs_for(filestub)
          end
        end
          .uniq
          .select(&:exist?)
          .map(&:to_s)
      end

      private

      sig { returns(String) }
      def runtime_log_name
        [
          "parallel_runtime_rspec", ("generic" if args.generic?), ("online" if args.online?), "log"
        ].compact.join(".")
      end

      sig { returns([T.nilable(String), T.nilable(String)]) }
      def setup_profiler
        test_prof = "#{HOMEBREW_LIBRARY_PATH}/tmp/test_prof"
        if args.stackprof?
          ENV["TEST_STACK_PROF"] = "1"
          prof_input_filename = "#{test_prof}/stack-prof-report-wall-raw-total.dump"
          prof_filename = "#{test_prof}/stack-prof-report-wall-raw-total.html"
        elsif args.vernier?
          ENV["TEST_VERNIER"] = "1"
        elsif args.ruby_prof?
          ENV["TEST_RUBY_PROF"] = "call_stack"
          prof_filename = "#{test_prof}/ruby-prof-report-call_stack-wall-total.html"
        end
        [prof_input_filename, prof_filename]
      end

      sig { params(files: T.nilable(T::Array[String])).returns([T::Array[String], T::Boolean]) }
      def spec_files(files)
        parallel = !args.no_parallel?

        only = args.only
        files ||= if only
          only.split(",").flat_map do |test|
            test_name, line = test.split(":", 2)
            tests = if line.present?
              parallel = false
              ["test/#{test_name}_spec.rb:#{line}"]
            else
              Dir.glob("test/{#{test_name},#{test_name}/**/*}_spec.rb")
            end
            raise UsageError, "Invalid `--only` argument: #{test}" if tests.blank?

            tests
          end
        else
          Dir.glob("test/**/*_spec.rb")
        end

        if only && files.blank?
          raise UsageError, "The `--only` argument requires a valid file or folder name!"
        end

        [files, parallel]
      end

      sig { params(seed: T.any(Integer, String)).returns(T::Array[String]) }
      def rspec_args(seed)
        bundle_args = %W[
          -I #{HOMEBREW_LIBRARY_PATH/"test"}
          --seed #{seed}
          --color
          --require spec_helper
        ]
        bundle_args << "--fail-fast" if args.fail_fast?
        bundle_args << "--dry-run" if args.load_only?
        profile = args.profile
        bundle_args << "--profile" << profile if profile
        bundle_args << "--tag" << "~needs_network" unless args.online?
        bundle_args << "--tag" << "~needs_ci" unless ENV["CI"]
        bundle_args
      end

      sig {
        params(files: T::Array[String], shard: String, parallel_rspec_log_path: String)
          .returns([T::Array[String], String])
      }
      def shard_files(files, shard, parallel_rspec_log_path)
        match = shard.match(%r{\A(\d+)/(\d+)\z})
        raise UsageError, "Invalid `--shard` argument: #{shard}" unless match

        shard_index = match[1].to_i
        shard_count = match[2].to_i
        if shard_count <= 1 || shard_index < 1 || shard_index > shard_count
          raise UsageError, "Invalid `--shard` argument: #{shard}"
        end

        files = ParallelTests::RSpec::Runner.tests_in_groups(
          files, shard_count, runtime_log: parallel_rspec_log_path
        ).fetch(shard_index - 1)

        # Each job can have different cached timings. Use its shard log only
        # to balance workers after the shared file partition is fixed.
        worker_log_path = "#{parallel_rspec_log_path}.shard-#{shard_index}-of-#{shard_count}"
        [files, worker_log_path]
      end

      sig { params(bundle_args: T::Array[String]).returns(T::Array[String]) }
      def os_bundle_args(bundle_args)
        # for generic tests, remove macOS or Linux specific tests
        non_linux_bundle_args(non_macos_bundle_args(bundle_args))
      end

      sig { params(bundle_args: T::Array[String]).returns(T::Array[String]) }
      def non_macos_bundle_args(bundle_args)
        bundle_args << "--tag" << "~needs_macos"
      end

      sig { params(bundle_args: T::Array[String]).returns(T::Array[String]) }
      def non_linux_bundle_args(bundle_args)
        bundle_args << "--tag" << "~needs_linux"
      end

      sig { params(files: T::Array[String]).returns(T::Array[String]) }
      def os_files(files)
        # for generic tests, remove macOS or Linux specific files
        non_linux_files(non_macos_files(files))
      end

      sig { params(files: T::Array[String]).returns(T::Array[String]) }
      def non_macos_files(files)
        files.grep_v(::Test::Helper::Files::MACOS_SPEC)
      end

      sig { params(files: T::Array[String]).returns(T::Array[String]) }
      def non_linux_files(files)
        files.grep_v(::Test::Helper::Files::LINUX_SPEC)
      end

      sig { params(filestub: String).returns(T::Array[Pathname]) }
      def specs_for(filestub)
        spec = Pathname("test/#{filestub}_spec.rb")
        return [spec] if spec.exist?

        specs = Pathname.glob("test/#{filestub}/*_spec.rb")
        return specs if specs.present? || filestub.exclude?("/")

        # Split implementations share the specs of the file that loads them.
        parent = File.dirname(filestub)
        parent = parent.delete_prefix("extend/") if parent.start_with?("extend/os/")
        if parent.start_with?("cmd/", "dev-cmd/") && !File.file?("#{parent}.rb")
          parent = parent.tr("_", "-")
        end
        return specs_for(parent) if File.file?("#{parent}.rb")

        [Pathname("test/#{parent}_spec.rb")]
      end

      sig { params(tag: String).returns(T::Array[Pathname]) }
      def tests_tagged_with(tag)
        escaped_tag = Regexp.escape(tag)
        rspec_declaration_methods = %w[describe context it specify example].join("|")
        rspec_declaration_regex = /^\s*(?:RSpec\.)?(?:#{rspec_declaration_methods})\b/
        # Match symbol tag syntax: `:tag_name`.
        symbol_tag_regex = /(?:^|[,(])\s*:#{escaped_tag}\b/
        # Match hash tag syntax: `tag_name: true/false/nil/value`.
        hash_tag_regex = /(?:^|[,(])\s*#{escaped_tag}:\s*(?:true|false|nil|:[a-z_]\w*|[a-z_]\w*)?/i

        Dir.glob("test/**/*_spec.rb").filter_map do |file|
          path = Pathname(file)
          next unless path.exist?

          tagged = path.read.each_line.any? do |line|
            is_rspec_declaration = line.match?(rspec_declaration_regex)
            has_tag = line.match?(symbol_tag_regex) || line.match?(hash_tag_regex)
            is_rspec_declaration && has_tag
          end
          next unless tagged

          path
        end
      end
    end

    require_relative "tests/simulated_os"
  end
end
