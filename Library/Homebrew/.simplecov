#!/usr/bin/env ruby
# frozen_string_literal: true

require "English"

SimpleCov.configure do
  merge_subprocesses true
  finalize_merge SimpleCov.final_result_process?
  coverage_dir File.expand_path("../test/coverage", File.realpath(__FILE__))
  root File.expand_path("..", File.realpath(__FILE__))
  command_name "brew"

  # enables branch coverage as well as, the default, line coverage
  enable_coverage :branch

  # ensure that we always default to line coverage
  primary_coverage :line

  if ENV["HOMEBREW_TESTS_COVERAGE"] == "full"
    # Only parallel workers simulate other operating systems before this is checked.
    # Without that, no single run covers the code of every platform.
    simulated = ENV.key?("TEST_ENV_NUMBER") && !ENV.fetch("HOMEBREW_TEST_SIMULATED_OSES", "").empty?
    minimum_coverage line: simulated ? 100 : 96
  end

  # We manage the result cache ourselves and the default of 10 minutes can be
  # too low causing results from some integration tests to be dropped. This
  # causes random fluctuations in test coverage.
  merge_timeout 86400

  at_fork do
    # be quiet, the parent process will be in charge of output and checking coverage totals
    SimpleCov.print_errors false
  end
end

SimpleCov.configure do
  excludes = ["test", "vendor"]
  subdirs = Dir.chdir(SimpleCov.root) { Pathname.glob("*") }
               .reject { |p| p.extname == ".rb" || excludes.include?(p.to_s) }
               .map { |p| "#{p}/**/*.rb" }.join(",")
  files = "{#{subdirs},*.rb}"

  command_name "brew:#{ENV.fetch("TEST_ENV_NUMBER", $PROCESS_ID)}"
  cover files

  skip(/^build\.rb$/)
  skip(/^config\.rb$/)
  skip(/^constants\.rb$/)
  skip(/^postinstall\.rb$/)
  skip(/^test\.rb$/)
  skip %r{^dev-cmd/tests\.rb$}
  skip %r{^sorbet/}
  skip %r{^test/}
  skip %r{^vendor/}
  skip %r{^yard/}

  require "rbconfig"
  # A run that simulates other operating systems loads their files as well.
  host_os = "#{RbConfig::CONFIG["host_os"]} #{ENV.fetch("HOMEBREW_TEST_SIMULATED_OSES", nil)}"
  skip %r{/os/mac} unless host_os.match?(/darwin|macos/)
  skip %r{/os/linux} unless host_os.include?("linux")
end

SimpleCov.configure do
  # Add groups and the proper project name to the output.
  project_name "Homebrew"
  group "Cask", %r{^cask(/|\.rb$)}
  group "Commands", [%r{^cmd/}, %r{^dev-cmd/}]
  group "Extensions", %r{^extend/}
  group "Livecheck", %r{^livecheck(/|\.rb$)}
  group "OS", [%r{^extend/os/}, %r{^os/}]
  group "Requirements", %r{^requirements/}
  group "RuboCops", %r{^rubocops/}
  group "Unpack Strategies", %r{^unpack_strategy(/|\.rb$)}
  group "Scripts", [
    /^brew\.rb$/,
    /^build\.rb$/,
    /^postinstall\.rb$/,
    /^test\.rb$/,
  ]
end
