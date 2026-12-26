# typed: strict
# frozen_string_literal: true

module Cask
  module Artifact
    class AbstractUninstall
      private

      # :signal should come after :quit so it can be used as a backup when :quit fails
      sig {
        params(signals: [String, String], command: T.nilable(T.class_of(SystemCommand)), _kwargs: T.anything).void
      }
      def uninstall_signal(*signals, command: nil, **_kwargs)
        signals = signals.flat_map do |pair|
          raise CaskInvalidError.new(cask, "Each #{stanza} :signal must consist of 2 elements.") if pair.size != 2

          signal, bundle_id = pair
          expand_bundle_id(bundle_id).map { |expanded_id| [signal, expanded_id] }
        end

        signals.each do |pair|
          signal, bundle_id = pair
          pids = running_processes(bundle_id).map(&:first)
          next if pids.none?

          if hosting_brew?(bundle_id)
            opoo "Skipping signalling application '#{bundle_id}' as `brew` is running inside it."
            next
          end

          pids.select! do |pid|
            uid = AbstractUninstall.owner_uid(pid)
            next true if uid == Process.uid

            reason = uid.nil? ? "its owner could not be determined" : "it is owned by another user"
            odebug "Skipping signalling PID #{pid} for '#{bundle_id}': #{reason}."
            false
          end
          next if pids.none?

          ohai "Signalling '#{signal}' to application ID '#{bundle_id}'"

          # Note that unlike :quit, signals are sent from the current user (not
          # upgraded to the superuser). This is a todo item for the future, but
          # there should be some additional thought/safety checks about that, as a
          # misapplied "kill" by root could bring down the system. The fact that we
          # learned the pid from AppleScript is already some degree of protection,
          # though indirect.
          odebug "Unix ids are #{pids.inspect} for processes with bundle identifier #{bundle_id}"
          begin
            Process.kill(signal, *pids)
          rescue Errno::EPERM => e
            opoo "Failed to kill #{bundle_id} PIDs #{pids.join(", ")} with signal #{signal}: #{e}"
          end
          sleep 3
        end
      end

      sig {
        params(
          login_items: T.any(String, T::Hash[Symbol, T.any(String, Pathname)]),
          command:     T.nilable(T.class_of(SystemCommand)),
          successor:   T.nilable(Cask),
          _kwargs:     T.anything,
        ).void
      }
      def uninstall_login_item(*login_items, command: nil, successor: nil, **_kwargs)
        return if successor

        derived_login_items = cask.artifacts.grep(App).map { |a| { path: a.target } }

        [*derived_login_items, *login_items].each do |item|
          type, id = if item.is_a?(Hash) && item.key?(:path)
            ["path", item[:path]]
          else
            ["name", item]
          end

          ohai "Removing login item #{id}"

          result = system_command(
            "osascript",
            args: [
              "-e",
              %Q(tell application "System Events" to delete every login item whose #{type} is #{id.to_s.inspect}),
            ],
          )

          unless result.success?
            opoo <<~EOS
              Removal of login item #{id} failed. Enable Automation access for "Terminal → System Events" in:
                #{::Cask::Utils.privacy_security_preference_pane("Automation")}
              if you haven't already.
            EOS
          end

          sleep 1
        end
      end

      # :kext should be unloaded before attempting to delete the relevant file
      sig { params(kexts: String, command: T.nilable(T.class_of(SystemCommand)), _kwargs: T.anything).void }
      def uninstall_kext(*kexts, command: nil, **_kwargs)
        kexts.each do |kext|
          ohai "Unloading kernel extension #{kext}"
          is_loaded = system_command!(
            "/usr/sbin/kextstat",
            args:         ["-l", "-b", kext],
            sudo:         true,
            sudo_as_root: true,
          ).stdout
          if is_loaded.length > 1
            system_command!(
              "/sbin/kextunload",
              args:         ["-b", kext],
              sudo:         true,
              sudo_as_root: true,
            )
            sleep 1
          end
          found_kexts = system_command!(
            "/usr/sbin/kextfind",
            args:         ["-b", kext],
            sudo:         true,
            sudo_as_root: true,
          ).stdout.chomp.lines
          found_kexts.each do |kext_path|
            ohai "Removing kernel extension #{kext_path}"
            system_command!(
              "/bin/rm",
              args:         ["-rf", kext_path],
              sudo:         true,
              sudo_as_root: true,
            )
          end
        end
      end
    end
  end
end
