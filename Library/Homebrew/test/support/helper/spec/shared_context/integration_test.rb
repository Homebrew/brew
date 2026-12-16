# typed: true
# frozen_string_literal: true

require "open3"

require "formula_installer"
require "uninstall"
require_relative "../integration_formulae"

RSpec::Matchers.define :be_a_success do
  match do |actual|
    status = actual.is_a?(Proc) ? actual.call : actual
    expect(status).to respond_to(:success?)
    status.success?
  end

  def supports_block_expectations?
    true
  end

  # It needs to be nested like this:
  #
  #   expect {
  #     expect {
  #       # command
  #     }.to be_a_success
  #   }.to output(something).to_stdout
  #
  # rather than this:
  #
  #   expect {
  #     expect {
  #       # command
  #     }.to output(something).to_stdout
  #   }.to be_a_success
  #
  def expects_call_stack_jump?
    true
  end
end

RSpec::Matchers.define_negated_matcher :be_a_failure, :be_a_success

RSpec.shared_examples "a documented command" do |command, shell: false|
  T.bind(self, T.class_of(RSpec::Core::ExampleGroup))

  it "shows its help", :integration_test do
    T.bind(self, T.all(RSpec::Core::ExampleGroup, Test::Helper::IntegrationTest))
    name = T.cast(command, String)
    shell_command = T.cast(shell, T::Boolean)
    expect { shell_command ? brew_sh("help", name) : brew("help", name) }.to be_a_success
  end
end

module Test
  module Helper
    module IntegrationTest
      extend T::Helpers

      requires_ancestor { Kernel }

      # Generate unique ID to be able to
      # properly merge coverage results.
      sig { returns(String) }
      def command_id
        Thread.current[:brew_integration_test_number] ||= 0
        test_number = Thread.current[:brew_integration_test_number] += 1
        "#{Process.pid}:#{ENV.fetch("TEST_ENV_NUMBER", "")}:#{test_number}"
      end

      # Runs a `brew` command with the test configuration
      # and with coverage reporting enabled.
      sig { params(args: T.untyped).returns(Process::Status) }
      def brew(*args)
        env = args.last.is_a?(Hash) ? args.pop : {}

        # Avoid warnings when HOMEBREW_PREFIX/bin is not in PATH.
        # Also include our extra commands directory.
        path = [
          env["PATH"],
          (HOMEBREW_LIBRARY_PATH/"test/support/helper/cmd").realpath.to_s,
          (HOMEBREW_PREFIX/"bin").realpath.to_s,
          ENV.fetch("PATH"),
        ].compact.join(File::PATH_SEPARATOR)

        env["HOMEBREW_AVOID_NESTED_SANDBOXING"] = "1"
        env["HOMEBREW_INTEGRATION_COVERAGE_DIR"] = ENV.fetch("HOMEBREW_INTEGRATION_COVERAGE_DIR", nil)
        env.merge!(
          "PATH"                            => path,
          "HOMEBREW_PATH"                   => path,
          "HOMEBREW_BREW_FILE"              => HOMEBREW_PREFIX/"bin/brew",
          "HOMEBREW_INTEGRATION_TEST"       => command_id,
          # Fail on repeated hashing of unchanged files that bypasses
          # `Downloadable::VerificationCache`.
          "HOMEBREW_CHECK_REPEATED_HASHING" => "1",
          "HOMEBREW_TEST_TMPDIR"            => TEST_TMPDIR,
          "HOMEBREW_DEV_CMD_RUN"            => "true",
          "HOMEBREW_ASK"                    => nil,
          "HOMEBREW_USE_RUBY_FROM_PATH"     => ENV.fetch("HOMEBREW_USE_RUBY_FROM_PATH", nil),
          "HOMEBREW_NO_INSTALL_FROM_API"    => ENV.fetch("HOMEBREW_NO_INSTALL_FROM_API", nil),
          "HOMEBREW_SORBET_RUNTIME"         => nil,
          "HOMEBREW_SORBET_RECURSIVE"       => nil,
          "GEM_HOME"                        => nil,
        )

        @ruby_args ||= begin
          ruby_args = HOMEBREW_RUBY_EXEC_ARGS.dup
          if ENV["HOMEBREW_TESTS_COVERAGE"]
            ruby_args << "-r#{HOMEBREW_LIBRARY_PATH}/test/support/helper/integration_coverage"
          end
          ruby_args << "-r#{HOMEBREW_LIBRARY_PATH}/test/support/helper/integration_mocks"
          ruby_args << "-e" << "$0 = ARGV.shift; load($0)"
          ruby_args << Utils::Path.resolved_path(HOMEBREW_LIBRARY_PATH/"brew.rb").to_s
        end

        Bundler.with_unbundled_env do
          stdout, stderr, status = Open3.capture3(env, *@ruby_args, *args)
          $stdout.print stdout
          $stderr.print stderr
          status
        end
      end

      # A copy, not a symlink: `bin/brew` resolves a symlinked entry point back
      # to the real repository.
      sig { returns(String) }
      def test_prefix_brew_sh
        test_prefix_library = HOMEBREW_PREFIX/"Library"
        test_prefix_library.mkpath
        FileUtils.ln_sf HOMEBREW_LIBRARY_PATH, test_prefix_library/"Homebrew"
        # `cp` would keep the touched file's non-executable mode.
        FileUtils.install HOMEBREW_BREW_FILE, HOMEBREW_PREFIX/"bin/brew", mode: 0755
        (HOMEBREW_PREFIX/"bin/brew").to_s
      end

      sig { params(args: T.untyped).returns(Process::Status) }
      def brew_sh(*args)
        env = args.last.is_a?(Hash) ? args.pop : {}
        env = {
          "HOMEBREW_USE_RUBY_FROM_PATH" => ENV.fetch("HOMEBREW_USE_RUBY_FROM_PATH", nil),
          "HOMEBREW_CACHE"              => HOMEBREW_CACHE.to_s,
          "HOMEBREW_INTEGRATION_TEST"   => command_id,
        }.merge(env)
        Bundler.with_unbundled_env do
          brew_sh_path = env.delete("HOMEBREW_BREW_SH")
          # Other specs assert the real prefix, which the test one is not.
          brew_sh_path ||= if RSpec.current_example.metadata[:test_prefix_taps]
            test_prefix_brew_sh
          else
            "#{ENV.fetch("HOMEBREW_PREFIX")}/bin/brew"
          end
          stdout, stderr, status = Open3.capture3(
            env,
            brew_sh_path,
            *args,
          )
          $stdout.print stdout
          $stderr.print stderr
          status
        end
      end
    end
  end
end

# These shared contexts starting with `when` don't make sense.
RSpec.shared_context "integration test" do # rubocop:disable RSpec/ContextWording
  T.bind(self, T.class_of(RSpec::Core::ExampleGroup))
  include Test::Helper::IntegrationTest

  around do |example|
    ENV["HOMEBREW_INTEGRATION_TEST"] = "1"
    (HOMEBREW_PREFIX/"bin").mkpath
    FileUtils.touch HOMEBREW_PREFIX/"bin/brew"

    example.run
  ensure
    FileUtils.rm_rf [HOMEBREW_PREFIX/"bin", HOMEBREW_PREFIX/"Library/Homebrew"]
    ENV.delete("HOMEBREW_INTEGRATION_TEST")
  end
end

RSpec.configure do |config|
  config.include_context "integration test", :integration_test
end
