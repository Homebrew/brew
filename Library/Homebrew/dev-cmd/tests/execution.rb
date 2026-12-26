# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Tests
      sig { params(files: T.nilable(T::Array[String])).void }
      def run_specs(files)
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

        if args.changed? && files.blank?
          opoo "No tests are directly associated with the changed files."
          return
        end

        parallel_rspec_log_name = [
          "parallel_runtime_rspec", ("generic" if args.generic?), ("online" if args.online?), "log"
        ].compact.join(".")

        parallel_rspec_log_path = File.join(ENV["CI"] ? "tests" : HOMEBREW_CACHE, parallel_rspec_log_name)
        worker_log_path = parallel_rspec_log_path
        parallel_args = ENV["CI"] ? %w[--combine-stderr --serialize-stdout] : %w[--nice]

        # Generate seed ourselves and output later to avoid multiple different
        # seeds being output when running parallel tests.
        seed = args.seed || rand(0xFFFF).to_i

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

        bundle_args = os_bundle_args(bundle_args)
        files = os_files(files)
        if (shard = args.shard)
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
        end
        if files.blank?
          raise UsageError, "No tests are available to run on this operating system." unless args.changed?

          opoo "No tests are available to run on this operating system."
          return
        end

        parallel_args += ["--runtime-log", File.file?(worker_log_path) ? worker_log_path : parallel_rspec_log_path]
        worker_log_path += ".partial" if only || args.changed? || args.fail_fast?
        ENV["PARALLEL_RSPEC_LOG_PATH"] = worker_log_path

        puts "Randomized with seed #{seed}"

        ENV["HOMEBREW_DEBUG"] = "1" if args.debug? # Used in spec_helper.rb to require the "debug" gem.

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

        if args.load_only?
          # RSpec line selectors do not affect dry runs, and parallel_tests
          # only accepts file paths.
          files = files.map { |file| file.sub(/:\d+\z/, "") }.uniq
          parallel_args += ["--test-file-limit", "1"]
          parallel_args += ["-n", "1"] unless parallel
          parallel = true
        end

        if parallel
          system("bundle", "exec", "parallel_rspec", *parallel_args,
                 "--", *bundle_args, "--", *files)
        else
          system("bundle", "exec", "rspec", *bundle_args, "--", *files)
        end
        Homebrew.failed = true unless $CHILD_STATUS.success?

        if args.stackprof?
          SystemCommand.safe_system "/bin/sh", "-c",
                                    "stackprof --d3-flamegraph #{prof_input_filename} > #{prof_filename}"
        end

        Utils::Browser.open prof_filename if prof_filename
      end
    end
  end
end
