# typed: strict
# frozen_string_literal: true

require "abstract_command"
require "download_queue"
require "extend/ENV"
require "sandbox"
require "timeout"

module Homebrew
  module DevCmd
    class Test < AbstractCommand
      cmd_args do
        description <<~EOS
          Run the test method provided by an installed formula.
          There is no standard output or return code, but generally it should notify the
          user if something is wrong with the installed formula.

          *Example:* `brew install jruby && brew test jruby`
        EOS
        switch "-f", "--force",
               description: "Test formulae even if they are unlinked."
        switch "--HEAD",
               description: "Test the HEAD version of a formula."
        switch "--keep-tmp",
               description: "Retain the temporary files created for the test."
        switch "--retry",
               description: "Retry if a testing fails."

        named_args :installed_formula, min: 1, without_api: CoreTap.instance.installed?
      end

      sig { override.void }
      def run
        Utils::GemSetup.install_bundler_gems!(groups: ["formula_test"], setup_path: false)

        require "formula_assertions"
        require "formula_free_port"
        require "utils/fork"

        optional_prefix_var_dirs = %w[var/cache var/log var/run]
        args.named.to_resolved_formulae.each do |f|
          # The API resolves aliases, but the Ruby test block lives in the installed keg.
          if f.loaded_from_api? && (tab = f.build).is_a?(Tab) && (tabfile = tab.tabfile)
            raise NoSuchKegError.new(f.name, tap: f.tap) if tab.tap && tab.tap != f.tap

            keg = Keg.new(tabfile.dirname)
            f = Formulary.resolve_from_path(
              keg/".brew/#{keg.name}.rb", spec: (:head if args.HEAD?), flags: args.flags_only
            )
          end

          # Cannot test uninstalled formulae
          unless f.latest_version_installed?
            ofail "Testing requires the latest version of #{f.full_name}"
            next
          end

          # Cannot test formulae without a test method
          unless f.test_defined?
            ofail "#{f.full_name} defines no test"
            next
          end

          # Don't test unlinked formulae
          if !args.force? && !f.keg_only? && !f.linked?
            ofail "#{f.full_name} is not linked"
            next
          end

          # Don't test formulae missing test dependencies
          missing_test_deps = f.recursive_dependencies do |dependent, dependency|
            next Dependable::PRUNE if dependency.installed?
            next if dependency.test? && dependent == f

            next Dependable::PRUNE unless dependency.required?
          end
          unless missing_test_deps.empty?
            outdated_test_deps, missing_test_deps = missing_test_deps.partition do |dependency|
              dependency.to_formula.any_version_installed?
            end
            if missing_test_deps.present?
              ofail "#{f.full_name} is missing test dependencies: #{missing_test_deps.join(" ")}\n" \
                    "Install with `brew install #{missing_test_deps.join(" ")}`."
            end
            if outdated_test_deps.present?
              ofail "#{f.full_name} has outdated test dependencies: #{outdated_test_deps.join(" ")}\n" \
                    "Upgrade them with `brew upgrade #{outdated_test_deps.join(" ")}`."
            end
            next
          end

          oh1 "Testing #{f.full_name}"

          env = ENV.to_hash

          begin
            download_queue = DownloadQueue.new
            begin
              f.enqueue_resources_and_patches(download_queue:, test: true)
              download_queue.fetch
              raise "Failed to fetch test resources." if download_queue.failed_downloads.any?
            ensure
              download_queue.shutdown
            end

            exec_args = Sandbox.ruby_command("test.rb", f.path, *args.options_only)

            exec_args << "--HEAD" if f.head?

            Mktemp.new("#{f.name}-test", retain: args.keep_tmp?).run(chdir: false) do |staging|
              testpath = staging.tmpdir
              raise "Test path is unexpectedly unset." if testpath.nil?

              ENV["HOMEBREW_TEST_PATH"] = testpath.to_s

              Sandbox.run_or_fork(
                *exec_args,
                step:                 "testing #{f.full_name}",
                warn_without_sandbox: false,
                retain_tmp:           args.keep_tmp?,
                debug:                args.debug?,
              ) do |sandbox|
                f.logs.mkpath
                sandbox.record_log(f.logs/"test.sandbox.log")
                sandbox.allow_write_temp_and_cache
                sandbox.allow_write_log(f)
                sandbox.allow_write_xcode
                sandbox.allow_write_path(HOMEBREW_PREFIX/"var/homebrew/locks")
                sandbox.deny_read_home
                optional_prefix_var_dirs.each do |dir|
                  sandbox.allow_write_path_if_exists HOMEBREW_PREFIX/dir
                end
                sandbox.deny_all_network unless f.class.network_access_allowed?(:test)
                sandbox.allow_network path: testpath, type: :subpath
              end
            # Preserve the parent's test directory for interactive debugging.
            rescue Exception # rubocop:disable Lint/RescueException
              staging.retain! if args.debug?
              raise
            end
          # Rescue any possible exception types.
          rescue Exception => e # rubocop:disable Lint/RescueException
            retry if retry_test?(f)

            require "utils/backtrace"
            ofail "#{f.full_name}: failed"
            $stderr.puts e, Utils::Backtrace.clean(e)
          ensure
            ENV.replace(env)
          end
        end
      end

      private

      sig { params(formula: Formula).returns(T::Boolean) }
      def retry_test?(formula)
        @test_failed ||= T.let(Set.new, T.nilable(T::Set[T.untyped]))
        if args.retry? && @test_failed.add?(formula)
          oh1 "Testing #{formula.full_name} (again)"
          formula.clear_cache
          ENV["RUST_BACKTRACE"] = "full"
          true
        else
          Homebrew.failed = true
          false
        end
      end
    end
  end
end
