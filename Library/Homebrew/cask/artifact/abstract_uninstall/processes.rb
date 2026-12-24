# typed: strict
# frozen_string_literal: true

module Cask
  module Artifact
    class AbstractUninstall
      # :quit/:signal must come before :kext so the kext will not be in use by a running process
      sig {
        params(
          bundle_ids: String,
          command:    T.nilable(T.class_of(SystemCommand)),
          upgrade:    T::Boolean,
          _kwargs:    T.anything,
        ).void
      }
      def uninstall_quit(*bundle_ids, command: nil, upgrade: false, **_kwargs)
        bundle_ids = bundle_ids.flat_map { |bundle_id| expand_bundle_id(bundle_id) }

        bundle_ids.each do |bundle_id|
          next unless running?(bundle_id)

          unless User.current&.gui?
            opoo "Not logged into a GUI; skipping quitting application ID '#{bundle_id}'."
            next
          end

          if hosting_brew?(bundle_id)
            opoo "Skipping quitting application '#{bundle_id}' as `brew` is running inside it."
            next
          end

          ohai "Quitting application '#{bundle_id}'..."

          quit_succeeded = T.let(false, T::Boolean)
          begin
            Timeout.timeout(10) do
              Kernel.loop do
                quit(bundle_id)

                next if running?(bundle_id)

                puts "Application '#{bundle_id}' quit successfully."
                quit_succeeded = true
                break
              end
            end
          rescue Timeout::Error
            opoo "Application '#{bundle_id}' did not quit."
          end

          bundle_ids_to_reopen << bundle_id if upgrade && quit_succeeded
        end
      end

      class << self
        sig { params(ancestor_bundle_ids: T.nilable(T::Array[String])).returns(T.nilable(T::Array[String])) }
        attr_writer :ancestor_bundle_ids
      end

      # Bundle IDs of the applications this `brew` process is running inside.
      # The ancestry of the `brew` process cannot change while it runs, so the
      # lookup is shared by every artifact of every cask in the same invocation.
      sig { returns(T::Array[String]) }
      def self.ancestor_bundle_ids
        @ancestor_bundle_ids ||= begin
          pids = [Process.pid]
          # `launchd` (PID 1) reports a parent of `0` rather than failing.
          while (ppid = parent_pid(pids.last)) && ppid > 1 && pids.exclude?(ppid)
            pids << ppid
          end

          pids.filter_map { |pid| bundle_identifier_for_pid(pid) }
        end
      end

      sig { params(_pid: Integer).returns(T.nilable(Integer)) }
      def self.parent_pid(_pid) = nil

      sig { params(_pid: Integer).returns(T.nilable(String)) }
      def self.bundle_identifier_for_pid(_pid) = nil

      sig { params(_pid: Integer).returns(T.nilable(Integer)) }
      def self.owner_uid(_pid) = nil

      private

      sig { params(bundle_id: String).returns(T::Array[[Integer, Integer, T.nilable(String)]]) }
      def running_processes(bundle_id)
        system_command!("/bin/launchctl", args: ["list"])
          .stdout
          .lines
          .drop(1)
          .map { |line| line.chomp.split("\t") }
          .map { |pid, state, id| [pid.to_i, state.to_i, id] }
          .select do |(pid, _, id)|
            pid.nonzero? && /\A(?:application\.)?#{Regexp.escape(bundle_id)}(?:\.\d+){0,2}\Z/.match?(id)
          end
      end

      sig { params(bundle_id: String).returns(T::Boolean) }
      def running?(bundle_id)
        script = <<~JAVASCRIPT
          'use strict';

          ObjC.import('stdlib')

          function run(argv) {
            try {
              var app = Application(argv[0])
              if (app.running()) {
                $.exit(0)
              }
            } catch (err) { }

            $.exit(1)
          }
        JAVASCRIPT

        system_command("osascript", args:         ["-l", "JavaScript", "-e", script, bundle_id],
                                    print_stderr: true).status.success? || false
      end

      # Whether the application with the given bundle ID is an ancestor of this
      # `brew` process, e.g. the terminal emulator the shell is running in.
      # Quitting or signalling it would take down `brew` itself.
      sig { params(bundle_id: String).returns(T::Boolean) }
      def hosting_brew?(bundle_id)
        AbstractUninstall.ancestor_bundle_ids.any? { |id| id.casecmp?(bundle_id) }
      end

      sig { params(bundle_id: String).returns(SystemCommand::Result) }
      def quit(bundle_id)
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

        system_command "osascript", args:         ["-l", "JavaScript", "-e", script, bundle_id],
                                    print_stderr: false
      end
      private :quit
    end
  end
end
