# typed: strict
# frozen_string_literal: true

module Cask
  module Artifact
    class AbstractUninstall
      sig { params(search: String).returns(T::Array[String]) }
      def find_launchctl_with_wildcard(search)
        regex = wildcard_pattern(search)
        system_command!("/bin/launchctl", args: ["list"])
          .stdout
          .lines
          .drop(1) # skip stdout column headers
          .filter_map do |line|
            pid, _state, id = line.chomp.split(/\s+/)
            id if pid.to_i.nonzero? && id&.match?(regex)
          end
      end

      private

      # :launchctl must come before :quit/:signal for cases where app would instantly re-launch
      sig { params(services: String, command: T.class_of(SystemCommand), _kwargs: T.anything).void }
      def uninstall_launchctl(*services, command:, **_kwargs)
        all_services = []

        # if launchctl item contains a wildcard, find matching process(es)
        services.each do |service|
          all_services << service unless service.include?("*")
          next unless service.include?("*")

          found_services = find_launchctl_with_wildcard(service)
          next if found_services.blank?

          found_services.each { |found_service| all_services << found_service }
        end

        all_services.each do |service|
          ohai "Removing launchctl service #{service}"
          remove_launchctl_service(service, command:, sudo: false)
          remove_launchctl_service(service, command:, sudo: true)
        end
      end

      sig { params(service: String, command: T.class_of(SystemCommand), sudo: T::Boolean).void }
      def remove_launchctl_service(service, command:, sudo:)
        paths = [
          "/Library/LaunchAgents/#{service}.plist",
          "/Library/LaunchDaemons/#{service}.plist",
        ]
        paths.each { |path| path.prepend(Dir.home).freeze } unless sudo
        paths = paths.map { |path| Pathname(path) }

        if sudo
          return if Homebrew::EnvConfig.no_sudo?

          if service_files_missing?(service, paths)
            result = command.run("/bin/launchctl", args: ["print", "system/#{service}"],
                                                   must_succeed: false, print_stderr: false)
            return if result.exit_status == LAUNCHCTL_SERVICE_NOT_FOUND_EXIT_CODE
          end
          return unless SystemCommand.sudo_available?
        end

        _, found, = Homebrew::Services::System.launchctl_find_service(service, sudo:)
        options = { must_succeed: false, sudo:, sudo_as_root: sudo }
        if found
          result = command.run("/bin/launchctl", args: ["remove", service], **options)
          return unless result.success?

          sleep 1
        end
        paths.select(&:exist?).each do |path|
          command.run("/bin/rm", args: ["-f", "--", path], **options)
        end

        return unless Pathname(service).exist?

        command.run("/bin/launchctl", args: ["unload", "-w", "--", service], **options)
        command.run("/bin/rm", args: ["-f", "--", service], **options)
        sleep 1
      end

      sig { params(service: String, paths: T::Array[Pathname]).returns(T::Boolean) }
      def service_files_missing?(service, paths)
        !Pathname(service).exist? &&
          paths.all? { |path| path.dirname.readable? && path.dirname.executable? && !path.exist? }
      end

      RUNNING_BUNDLE_IDS_SCRIPT = <<~JAVASCRIPT
        'use strict';

        ObjC.import('AppKit')

        function run() {
          var apps = $.NSWorkspace.sharedWorkspace.runningApplications
          var bundleIds = []

          for (var i = 0; i < apps.count; i++) {
            var bundleId = apps.objectAtIndex(i).bundleIdentifier
            if (!bundleId.isNil()) {
              bundleIds.push(ObjC.unwrap(bundleId))
            }
          }

          return bundleIds.join("\\n")
        }
      JAVASCRIPT
      private_constant :RUNNING_BUNDLE_IDS_SCRIPT

      # Expands a `*` wildcard to the bundle IDs of matching running applications.
      sig { params(bundle_id: String).returns(T::Array[String]) }
      def expand_bundle_id(bundle_id)
        return [bundle_id] unless bundle_id.include?("*")

        # Listing running applications needs a GUI session, so warn once for the
        # pattern rather than enumerating and matching nothing.
        unless User.current&.gui?
          opoo "Not logged into a GUI; skipping applications matching '#{bundle_id}'."
          return []
        end

        # Anchored so that e.g. `com.example*` cannot match `org.other.com.example`,
        # and case-insensitive because `Application()` resolves bundle IDs that way.
        running_bundle_ids.grep(/\A#{wildcard_pattern(bundle_id)}\z/i)
      end

      # Translates a `*` wildcard into a regular expression fragment, leaving the
      # rest of the ID literal. Anchoring and case are left to the caller.
      sig { params(search: String).returns(String) }
      def wildcard_pattern(search)
        Regexp.escape(search).gsub("\\*", ".*")
      end

      sig { returns(T::Array[String]) }
      def running_bundle_ids
        @running_bundle_ids ||= system_command(
          "osascript", args: ["-l", "JavaScript", "-e", RUNNING_BUNDLE_IDS_SCRIPT], print_stderr: true
        ).stdout.split("\n").map(&:strip).reject(&:empty?)
      end
    end
  end
end
