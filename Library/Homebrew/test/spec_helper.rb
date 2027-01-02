# typed: true
# frozen_string_literal: true

if ENV["HOMEBREW_TESTS_COVERAGE"]
  require "simplecov"
  require "simplecov-cobertura"
  SimpleCov.start
  require_relative "support/helper/integration_coverage"
  Homebrew::TestIntegrationCoverage.prepare!

  formatters = [
    SimpleCov::Formatter::HTMLFormatter,
    SimpleCov::Formatter::CoberturaFormatter,
  ]
  SimpleCov.formatters = SimpleCov::Formatter::MultiFormatter.new(formatters)
end

require_relative "../standalone"
require_relative "../warnings"

Warnings.fail_on(/circular require considered harmful/)
Warnings.ignore(/CGI library is removed from Ruby 4\.0\./) { require "cgi" }

require "test-prof"

require "rubocop"

require "rubocop/rspec/support"
require "find"
require "timeout"

$LOAD_PATH.unshift(File.expand_path("#{ENV.fetch("HOMEBREW_LIBRARY")}/Homebrew/test/support/lib"))

require_relative "support/extend/cacheable"

case ENV.fetch("HOMEBREW_TEST_SIMULATED_OS", nil)
when "generic_os" then ENV["HOMEBREW_TEST_GENERIC_OS"] = "1"
# `brew.sh` only sets this on macOS.
when "macos" then ENV["HOMEBREW_MACOS_VERSION"] ||= ENV.fetch("HOMEBREW_MACOS_NEWEST_SUPPORTED")
end

require_relative "../global"
require "test/support/helper/simulated_linux" if ENV["HOMEBREW_TEST_SIMULATED_OS"] == "linux"
require "test/support/helper/simulated_macos" if ENV["HOMEBREW_TEST_SIMULATED_OS"] == "macos"

require "messages"
require "system_command"
require "sandbox"

require "debug" if ENV["HOMEBREW_DEBUG"]

require "test/support/quiet_progress_formatter"
require "test/support/helper/api_hashable"
require "test/support/helper/cask"
require "test/support/helper/files"
require "test/support/helper/fixtures"
require "test/support/helper/formula"
require "test/support/helper/mktmpdir"
require "test/support/helper/subcommand"
require "test/support/helper/test_each"
require "test/support/helper/version_change"

require "test/support/helper/spec/shared_context/homebrew_cask"
require "test/support/helper/spec/shared_context/integration_test"
require "test/support/helper/spec/shared_context/trust_store"
require "test/support/helper/spec/shared_examples/formulae_exist"

TEST_DIRECTORIES = [
  CoreTap.instance.path/"Formula",
  HOMEBREW_CACHE,
  HOMEBREW_CACHE_FORMULA,
  HOMEBREW_CACHE/"api",
  HOMEBREW_CELLAR,
  HOMEBREW_LOCKS,
  HOMEBREW_LOGS,
  HOMEBREW_TEMP,
  HOMEBREW_TEMP_CELLAR,
  HOMEBREW_TEMP_CASKROOM,
  HOMEBREW_ALIASES,
].freeze

module Test
  module Helper
    module Dependencies
      extend T::Helpers

      requires_ancestor { Kernel }
      requires_ancestor { RSpec::Core::Pending }

      # Missing prerequisites skip locally and fail on CI. `brew test-bot`'s
      # portable-ruby validation runs this suite in homebrew-core build
      # containers that intentionally lack some tools, so skip there too.
      def ensure_test_dependency!(available, message)
        return if available

        raise message if ENV["CI"] && !ENV["HOMEBREW_TEST_BOT"]

        RSpec.current_example.metadata[:missing_test_dependency] = true
        skip message
      end

      # Returns diagnostics for pending or filtered examples assigned to this CI worker.
      # Only unmet :needs_macos, :needs_linux, :needs_generic_os or :needs_network requirements
      # and prerequisites missing under `brew test-bot` permit a skip.
      def self.unexpected_ci_skips(examples)
        examples.filter_map do |example|
          metadata = example.metadata
          result = example.execution_result
          next if [:passed, :failed].include?(result.status)
          next if metadata[:missing_test_dependency]

          next if metadata[:needs_network] && !ENV["HOMEBREW_TEST_ONLINE"]
          next if unsupported_os?(metadata)

          reason = result.pending_message || "filtered out"
          "#{example.location} #{example.full_description} (#{reason})"
        end
      end

      sig { params(metadata: T::Hash[Symbol, Object]).returns(T::Boolean) }
      private_class_method def self.unsupported_os?(metadata)
        # An example requiring both operating systems can never run.
        return true if metadata[:needs_macos] && !metadata[:needs_linux] && !OS.mac?
        return true if metadata[:needs_linux] && !metadata[:needs_macos] && !OS.linux?
        return true if metadata[:needs_generic_os] && (OS.mac? || OS.linux?)

        false
      end
    end
  end
end

require "test/support/sorbet_doubles" if ENV["HOMEBREW_SORBET_RUNTIME"]

# Keep suite-wide configuration and lifecycle hooks together so their ordering remains visible.
RSpec.configure do |config| # rubocop:disable Metrics/BlockLength
  config.order = :random

  config.raise_errors_for_deprecations!
  config.warnings = true
  config.raise_on_warning = true
  config.disable_monkey_patching!

  config.filter_run_when_matching :focus unless ENV["CI"]

  # Include the file's implicit OS requirement so CI detects conflicting example tags
  # and a simulated operating system can select its examples by tag.
  config.define_derived_metadata(file_path: Test::Helper::Files::MACOS_SPEC) { |m| m[:needs_macos] = true }
  config.define_derived_metadata(file_path: Test::Helper::Files::LINUX_SPEC) { |m| m[:needs_linux] = true }

  if ENV["CI"]
    # Resolve line selectors after all declarations have loaded and before RSpec
    # clears its example groups if every example on this worker is filtered out.
    def config.load_spec_files
      T.bind(self, RSpec::Core::Configuration)

      super.tap do
        selected = RSpec.world.all_examples
        if (locations = inclusion_filter[:locations])
          # A line passed to --only narrows just the file it belongs to.
          selected.reject! do |example|
            locations.fetch(File.expand_path(example.metadata[:rerun_file_path]), []).any? &&
              !inclusion_filter.include_example?(example)
          end
        end

        after(:suite) do
          next if RSpec.world.wants_to_quit

          skipped = Test::Helper::Dependencies.unexpected_ci_skips(selected)
          raise "Unexpected CI skips:\n#{skipped.join("\n")}" unless skipped.empty?
        end
      end
    end
  end

  config.silence_filter_announcements = true if ENV["TEST_ENV_NUMBER"]

  # Improve backtrace formatting
  config.filter_gems_from_backtrace "sorbet-runtime"
  config.backtrace_exclusion_patterns << %r{test/spec_helper\.rb}

  config.expect_with :rspec do |c|
    c.max_formatted_output_length = 200
  end

  config.expect_with :rspec do |expectations|
    # This option will default to `true` in RSpec 4. It makes the `description`
    # and `failure_message` of custom matchers include text for helper methods
    # defined using `chain`, e.g.:
    #     be_bigger_than(2).and_smaller_than(4).description
    #     # => "be bigger than 2 and smaller than 4"
    # ...rather than:
    #     # => "be bigger than 2"
    expectations.include_chain_clauses_in_custom_matcher_descriptions = true
  end
  config.mock_with :rspec do |mocks|
    # Prevents you from mocking or stubbing a method that does not exist on
    # a real object. This is generally recommended and will default to
    # `true` in RSpec 4.
    mocks.verify_partial_doubles = true
  end
  config.shared_context_metadata_behavior = :apply_to_host_groups

  [:integration_test, :needs_network].each do |tag|
    config.define_derived_metadata(tag) { |metadata| metadata[:timeout] ||= 120 }
  end

  # Never truncate output objects.
  RSpec::Support::ObjectFormatter.default_instance.max_formatted_output_length = nil

  config.include(RuboCop::RSpec::ExpectOffense)

  config.include(Test::Helper::Cask)
  config.include(Test::Helper::Fixtures)
  config.include(Test::Helper::Formula)
  config.include(Test::Helper::VersionChange)
  config.include(Test::Helper::MkTmpDir)
  config.include(Test::Helper::Subcommand)
  config.include(Test::Helper::Dependencies)

  config.extend(Test::Helper::TestEach)

  # Enable aggregate failures by default
  config.define_derived_metadata do |metadata|
    metadata[:aggregate_failures] = true unless metadata.key?(:aggregate_failures)
  end

  config.before(:each, :needs_linux) do
    skip "Not running on Linux." unless OS.linux?
  end

  config.before(:each, :needs_macos) do
    skip "Not running on macOS." unless OS.mac?
  end

  config.before(:each, :needs_generic_os) do
    skip "Not running on a generic OS." if OS.mac? || OS.linux?
  end

  if (simulated_os = ENV.fetch("HOMEBREW_TEST_SIMULATED_OS", nil))
    # RSpec ignores a tag filter for an example selected by line.
    config.before do |example|
      skip "Not a test for #{simulated_os}." if example.metadata.values_at(:"needs_#{simulated_os}", :every_os).none?
    end
  end

  config.before(:each, :needs_ci) do
    skip "Not running on CI." unless ENV["CI"]
  end

  config.before(:each, :needs_jq) do
    ensure_test_dependency!(which("jq"), "jq is not installed.")
  end

  config.before(:each, :needs_network) do
    skip "Requires network connection." unless ENV["HOMEBREW_TEST_ONLINE"]
  end

  config.before(:each, :needs_daemon_manager) do
    ensure_test_dependency!(which("systemctl") || which("launchctl"), "No LaunchCTL or SystemD found.")
  end

  config.before(:each, :uses_sandbox) do
    next if !Sandbox.available? || Sandbox.inherited_sandbox? || !Sandbox.nested_sandbox?

    ensure_test_dependency!(Sandbox.privileged_group.nil?,
                            "Relying on the outer sandbox requires an unprivileged user.")
  end

  config.before do |example|
    next if example.metadata.key?(:needs_network)
    next if example.metadata.key?(:needs_utils_curl)

    allow(Utils::Curl).to receive(:curl_executable).and_raise(<<~ERROR)
      Unexpected call to Utils::Curl.curl_executable without setting :needs_network or :needs_utils_curl.
    ERROR
  end

  config.before do
    ENV["HOMEBREW_SUDO_CHECKED"] = "1"
    allow(Homebrew).to receive(:messages).and_return(Messages.new)
    allow(Utils).to receive(:sleep)
    allow(DevelopmentTools).to receive_messages(needs_build_formulae?: false, needs_libc_formula?: false)
    # Worker boundaries are exercised separately in sandbox_operation_spec.rb.
    allow(Sandbox).to receive(:isolate_operation?).and_return(false)
  end

  config.before(:each, :no_api) do
    ENV["HOMEBREW_NO_INSTALL_FROM_API"] = "1"
  end

  svn_path_dirs = T.let(nil, T.nilable(T::Array[Pathname]))
  svn_skip_reason = T.let(nil, T.nilable(String))
  svn_client_path_dirs = T.let(nil, T.nilable(T::Array[Pathname]))
  svn_client_skip_reason = T.let(nil, T.nilable(String))

  config.define_derived_metadata(:needs_svnadmin) do |metadata|
    metadata[:needs_svn] = true
  end

  config.before(:each, :needs_svn) do
    ensure_test_dependency!(false, svn_client_skip_reason) if svn_client_skip_reason
    if svn_client_path_dirs
      ENV["PATH"] = PATH.new(ENV.fetch("PATH")).append(svn_client_path_dirs).to_s
      next
    end

    svn_paths = PATH.new(ENV.fetch("PATH"))

    svn_shim = HOMEBREW_SHIMS_PATH/"shared/svn"
    unless SystemCommand.quiet_system svn_shim, "--version"
      svn_client_skip_reason = "Subversion is not installed."
      ensure_test_dependency!(false, svn_client_skip_reason)
    end

    svn_shim_path = Utils.popen_read(svn_shim, "--homebrew=print-path").chomp.presence
    svn_paths.prepend(Pathname(svn_shim_path).dirname) if svn_shim_path

    if (svn = which("svn", svn_paths))
      svn_client_path_dirs = [svn.dirname]
      ENV["PATH"] = PATH.new(ENV.fetch("PATH")).append(svn_client_path_dirs).to_s
    else
      svn_client_skip_reason = "svn is not installed."
      ensure_test_dependency!(false, svn_client_skip_reason)
    end
  end

  config.before(:each, :needs_svnadmin) do
    ensure_test_dependency!(false, svn_skip_reason) if svn_skip_reason
    if svn_path_dirs
      ENV["PATH"] = PATH.new(ENV.fetch("PATH")).append(svn_path_dirs).to_s
      next
    end

    if (svnadmin = which("svnadmin"))
      svn_path_dirs = [svnadmin.dirname]
      ENV["PATH"] = PATH.new(ENV.fetch("PATH")).append(svn_path_dirs).to_s
    else
      svn_skip_reason = "svnadmin is not installed."
      ensure_test_dependency!(false, svn_skip_reason)
    end
  end

  config.before(:each, :needs_unzip) do
    ensure_test_dependency!(which("unzip"), "Unzip is not installed.")
  end

  config.around do |example|
    Homebrew.raise_deprecation_exceptions = true
    Homebrew.auditing = false

    Tap.installed.each(&:clear_cache)
    Cacheable::Registry.clear_all_caches
    FormulaInstaller.attempted.clear
    FormulaInstaller.installed.clear
    FormulaInstaller.fetched.clear
    Utils::Curl.clear_path_cache

    TEST_DIRECTORIES.each(&:mkpath)

    failed = Homebrew.failed?
    begin
      example.run
    ensure
      Homebrew.failed = failed
    end
  end

  config.around do |example|
    initial_dirs = Keg.prefix_subdirectories
    files_before_test = Test::Helper::Files.find_files

    begin
      example.run
    ensure
      Tap.all.each(&:clear_cache)
      Cacheable::Registry.clear_all_caches

      # Refuse to clean a config home outside the sandboxed `HOME`, else this deletes the user's
      # real `~/.homebrew/trust.json`; canonicalise first so `..`/symlinks can't slip past.
      home = Pathname(Dir.home).realpath
      user_config_home = Pathname(ENV.fetch("HOMEBREW_USER_CONFIG_HOME")).expand_path
      resolved_ancestor = user_config_home.ascend.find(&:exist?)&.realpath
      unless resolved_ancestor&.ascend&.include?(home)
        raise "HOMEBREW_USER_CONFIG_HOME (#{user_config_home}) is not sandboxed under HOME (#{Dir.home})"
      end

      FileUtils.rm_rf [
        *TEST_DIRECTORIES,
        *Keg.must_exist_subdirectories,
        HOMEBREW_LINKED_KEGS,
        HOMEBREW_PINNED_KEGS,
        HOMEBREW_PINNED_CASKS,
        user_config_home/"trust.json",
        HOMEBREW_PREFIX/"Caskroom",
        HOMEBREW_PREFIX/"var/homebrew/sandbox",
        HOMEBREW_PREFIX/"Frameworks",
        HOMEBREW_LIBRARY/"Taps/homebrew/homebrew-cask",
        HOMEBREW_LIBRARY/"Taps/homebrew/homebrew-bar",
        HOMEBREW_LIBRARY/"Taps/homebrew/homebrew-foo",
        HOMEBREW_LIBRARY/"Taps/homebrew/homebrew-test-bot",
        HOMEBREW_LIBRARY/"Taps/homebrew/homebrew-shallow",
        HOMEBREW_LIBRARY/"PinnedTaps",
        HOMEBREW_REPOSITORY/".git",
        CoreTap.instance.path/".git",
        CoreTap.instance.alias_dir,
        CoreTap.instance.path/"formula_renames.json",
        CoreTap.instance.path/"tap_migrations.json",
        CoreTap.instance.path/"audit_exceptions",
        CoreTap.instance.path/"style_exceptions",
        *Pathname.glob("#{HOMEBREW_CELLAR}/*/"),
        HOMEBREW_LIBRARY_PATH/"test/.vscode",
        HOMEBREW_LIBRARY_PATH/"test/.cursor",
        HOMEBREW_LIBRARY_PATH/"test/Library",
      ]
      (Keg.prefix_subdirectories - initial_dirs).each { |dir| Utils::Path.rmdir_if_possible(dir) unless dir.symlink? }

      files_after_test = Test::Helper::Files.find_files

      diff = Set.new(files_before_test) ^ Set.new(files_after_test)
      changed_files = diff.map { |f| "  #{f}" }.join("\n")
      expect(diff).to be_empty, <<~EOS
        file leak detected:
        #{changed_files}
      EOS
    end
  end

  config.around do |example|
    env = ENV.to_hash # dup doesn't work on ENV
    stdout = $stdout.clone
    stderr = $stderr.clone
    stdin = $stdin.clone

    begin
      example.run
    ensure
      ENV.replace(env)
      Homebrew::SimulateSystem.clear
      Context.current = Context::ContextStruct.new
      # `with_context` leaves the context it restored in the thread, where it would override the line above.
      Thread.current[:context] = nil
      # Shut down and drop any memoized download queue so an example that
      # stubbed `DownloadQueue.new` cannot leak a double into later examples
      # or the `at_exit` shutdown hook.
      Homebrew::DownloadQueue.reset_default if defined?(Homebrew::DownloadQueue)

      $stdout.reopen(stdout)
      $stderr.reopen(stderr)
      $stdin.reopen(stdin)
      stdout.close
      stderr.close
      stdin.close
    end
  end

  config.around do |example|
    # Link original API cache files to test cache directory.
    source_api_cache = Pathname("#{ENV.fetch("HOMEBREW_CACHE")}/api")
    (HOMEBREW_CACHE/"api/internal").mkpath
    source_api_cache.glob("{,internal/}*.{json,txt}").each do |path|
      internal = path.parent != source_api_cache
      next if internal && path.basename.to_s.start_with?("packages.")

      target = HOMEBREW_CACHE/"api"/path.relative_path_from(source_api_cache)
      next if target.exist?

      if path.extname == ".txt"
        FileUtils.cp path, target
      elsif internal
        FileUtils.ln path, target
      else
        FileUtils.ln_s path, target
      end
    end

    example.run
  end

  config.around do |example|
    source_api_internal_cache = Pathname("#{ENV.fetch("HOMEBREW_CACHE")}/api/internal")
    target_api_internal_cache = HOMEBREW_CACHE/"api/internal"
    # The real cache can hold package API files for multiple OS tags. Fan out
    # from one source so generated test-cache aliases do not collide.
    package_name = "packages.#{Homebrew::SimulateSystem.current_tag}.jws.json"
    package_path = source_api_internal_cache/package_name
    package_path = source_api_internal_cache.glob("packages.*.jws.json").first unless package_path.exist?

    if package_path
      # Only the `cp` of a real Mac can clone.
      if OS.mac? && !ENV.key?("HOMEBREW_TEST_SIMULATED_OS")
        # Clone the signed envelope and its verified cache together. The index
        # checks the envelope's mtime, and tests may touch their own copy.
        sidecars = source_api_internal_cache.glob("#{package_path.basename}.payload{,.index}")
        Kernel.system("/bin/cp", "-cnp", package_path, *sidecars, target_api_internal_cache, exception: true)
        package_path = target_api_internal_cache/package_path.basename
      else
        # Generic tests use the host's package data under the generic tag.
        %w[.payload .payload.index].each do |suffix|
          source = "#{package_path}#{suffix}"
          File.link(source, target_api_internal_cache/"#{package_name}#{suffix}") if File.exist?(source)
        end
      end

      [:generic, :linux, :macos, *MacOSVersion::SYMBOLS.keys].product([:arm, :intel]).each do |system, arch|
        tag = Utils::Bottles::Tag.new(system:, arch:)
        target = target_api_internal_cache/"packages.#{tag}.jws.json"
        FileUtils.ln package_path, target unless target.exist?
      end
    end

    example.run
  end

  config.around do |example|
    if example.metadata.keys.exclude?(:focus) && !ENV.key?("HOMEBREW_VERBOSE_TESTS")
      $stdout.reopen(File::NULL)
      $stderr.reopen(File::NULL)
      $stdin.reopen(File::NULL)
    end

    Timeout.timeout(example.metadata.fetch(:timeout, 60)) { example.run }
  rescue Timeout::Error, SystemExit => e
    example.example.set_exception(e)
  end
end

RSpec::Matchers.define_negated_matcher :exclude, :include
RSpec::Matchers.define_negated_matcher :not_to_exist, :exist
RSpec::Matchers.define_negated_matcher :not_to_output, :output
RSpec::Matchers.alias_matcher :have_failed, :be_failed

# Match consecutive elements in an array.
RSpec::Matchers.define :array_including_cons do |*cons|
  match do |actual|
    expect(actual.each_cons(cons.size)).to include(cons)
  end
end
