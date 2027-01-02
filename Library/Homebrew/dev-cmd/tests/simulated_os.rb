# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Tests
      private

      # The tests that this operating system can run by pretending to be another one, by the name in
      # their `needs_` tag. An example tagged `every_os` tests code that differs for each of them.
      sig { params(files: T::Array[String]).returns(T::Hash[String, T::Array[String]]) }
      def simulated_os_files(files)
        # CI has a runner for each of them and a profile or shard is of the tests for this operating system.
        return {} if ENV["CI"] || args.generic? || args.load_only? || args.shard ||
                     args.stackprof? || args.vernier? || args.ruby_prof?

        os_specs = { "linux" => ::Test::Helper::Files::LINUX_SPEC, "macos" => ::Test::Helper::Files::MACOS_SPEC }
        simulated_oses.to_h do |os|
          os_files = files.select do |file|
            path = file.sub(/:\d+\z/, "")
            os_specs[os]&.match?(file) ||
              (File.file?(path) && File.read(path).match?(/\b(?:needs_#{os}|every_os)\b/))
          end
          [os, os_files]
        end.compact_blank
      end

      sig { returns(T::Array[String]) }
      def simulated_oses = []

      # Homebrew chooses its extensions for an operating system as it is loaded, so the tests for
      # each other one need their own process. They are the first workers, which `.rspec_parallel` configures.
      sig {
        params(files: T::Array[String], simulated_files: T::Hash[String, T::Array[String]],
               parallel_args: T::Array[String], bundle_args: T::Array[String], seed: T.any(Integer, String)).void
      }
      def run_parallel_specs(files, simulated_files, parallel_args:, bundle_args:, seed:)
        if simulated_files.present?
          ENV["HOMEBREW_TEST_SIMULATED_OSES"] = simulated_files.keys.join(",")
          # A file can also be in another worker, which `parallel_tests` only allows by another path.
          worker_files = simulated_files.values.map { |os_files| os_files.map { |file| File.expand_path(file) } }
          files += worker_files.flatten.uniq
          # Extra workers, as they finish long before the others.
          workers = ParallelTests.determine_number_of_processes(nil) + worker_files.length
          parallel_args += ["-n", workers.to_s, "--specify-groups", worker_files.map { it.join(",") }.join("|")]
          bundle_args = rspec_args(seed)
        end
        system("bundle", "exec", "parallel_rspec", *parallel_args, "--", *bundle_args, "--", *files)
        Homebrew.failed = true unless $CHILD_STATUS.success?
      end

      sig {
        params(files: T::Array[String], simulated_files: T::Hash[String, T::Array[String]],
               bundle_args: T::Array[String], seed: T.any(Integer, String)).void
      }
      def run_serial_specs(files, simulated_files, bundle_args:, seed:)
        ENV["HOMEBREW_TEST_SIMULATED_OSES"] = simulated_files.keys.join(",")
        if files.present?
          system("bundle", "exec", "rspec", *bundle_args, "--", *files)
          Homebrew.failed = true unless $CHILD_STATUS.success?
        end

        simulated_files.each do |os, os_files|
          break if args.fail_fast? && Homebrew.failed?

          ohai "Running the tests for #{os.tr("_", " ")} by simulating it"
          with_env(HOMEBREW_TEST_SIMULATED_OS: os) do
            system("bundle", "exec", "rspec", *rspec_args(seed), "--tag", "needs_#{os}", "--tag", "every_os",
                   "--", *os_files)
          end
          Homebrew.failed = true unless $CHILD_STATUS.success?
        end
      end
    end
  end
end
