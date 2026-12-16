# typed: strict
# frozen_string_literal: true

module Cask
  module CI
    module ZapCheck
      sig { params(apps: T::Array[Pathname]).void }
      def self.exercise(apps)
        return if apps.empty?

        apps.each do |app|
          # Gatekeeper blocks `open` on quarantined apps and the quarantine
          # attribute has already been verified during `brew install`.
          system_command "/usr/bin/xattr", args: ["-dr", "com.apple.quarantine", app.to_s], print_stderr: false
          launch app

          puts "Warning: #{app} was not running after #{LAUNCH_TIMEOUT} seconds." unless wait_until(LAUNCH_TIMEOUT) do
            running?(app)
          end
        end

        sleep SETTLE_SECONDS

        quit apps
      end

      sig { params(app: Pathname).void }
      def self.launch(app)
        result = system_command "/usr/bin/open", args: ["-g", app.to_s], print_stderr: false,
                                                 timeout: LAUNCH_TIMEOUT
        return if result.success?

        puts "Warning: Failed to open #{app} (exit status: #{result.exit_status}):"
        puts result.merged_output
      rescue Timeout::Error
        puts "Warning: Timed out opening #{app} after #{LAUNCH_TIMEOUT} seconds."
      end

      # Ask the app to quit the same way `uninstall quit:` does, which also prompts
      # `cfprefsd` to write the app's preferences to disk, where `brew generate-zap`
      # can find them. An app that ignores the request is left running: signalling
      # it instead denies it the chance to undo any system-wide changes it made.
      sig { params(apps: T::Array[Pathname]).void }
      def self.quit(apps)
        apps.each do |app|
          script = <<~JAVASCRIPT
            'use strict';

            ObjC.import('stdlib')

            function run(argv) {
              var app = Application(argv[0])

              try {
                app.quit()
              } catch (err) {
                if (app.running()) {
                  $.exit(1)
                }
              }

              $.exit(0)
            }
          JAVASCRIPT
          system_command "osascript", args: ["-l", "JavaScript", "-e", script, app.to_s], print_stderr: false

          next if wait_until(QUIT_TIMEOUT) { !running?(app) }

          puts "Warning: #{app} did not quit when asked; leaving it running."
        end

        sleep 3
      end

      sig { params(app: Pathname).returns(T::Boolean) }
      def self.running?(app)
        system_command("/usr/bin/pgrep", args: ["-f", process_pattern(app)], print_stderr: false).success?
      end

      sig { params(app: Pathname).returns(String) }
      def self.process_pattern(app)
        "^#{Regexp.escape("#{app}/")}"
      end

      sig { params(timeout: Integer, block: T.proc.returns(T::Boolean)).returns(T::Boolean) }
      def self.wait_until(timeout, &block)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
        loop do
          return true if yield
          return false if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

          sleep 0.5
        end
      end
    end
  end
end
