# typed: strict
# frozen_string_literal: true

module Cask
  module Artifact
    class Moved
      sig {
        overridable.params(
          skip:      T::Boolean,
          force:     T::Boolean,
          adopt:     T::Boolean,
          verbose:   T::Boolean,
          successor: T.nilable(Cask),
          upgrade:   T::Boolean,
          reinstall: T::Boolean,
          command:   T.class_of(SystemCommand),
        ).void
      }
      def uninstall_phase(skip: false, force: false, adopt: false, verbose: false, successor: nil, upgrade: false,
                          reinstall: false, command: SystemCommand)
        move_back(skip:, force:, adopt:, successor:, command:)
      end

      private

      sig {
        params(
          skip:      T::Boolean,
          force:     T::Boolean,
          adopt:     T::Boolean,
          command:   T.class_of(SystemCommand),
          successor: T.nilable(Cask),
        ).void
      }
      def move_back(skip: false, force: false, adopt: false, command: SystemCommand, successor: nil)
        linked = source.symlink? && source.dirname.join(source.readlink) == target

        if !linked && Utils.path_occupied?(source)
          message = "It seems there is already #{self.class.english_article} " \
                    "#{self.class.english_name} at '#{source}'"
          raise CaskError, "#{message}." if !force && !adopt

          opoo "#{message}; overwriting."
          delete(source, force:, successor:, command:)
        end

        unless target.exist?
          source.unlink if linked
          return if skip || force

          raise CaskError, "It seems the #{self.class.english_name} source '#{target}' is not there."
        end

        ohai "Backing up #{self.class.english_name} '#{target.basename}' to '#{source}'"
        source.dirname.mkpath

        backup_dir = Pathname(Dir.mktmpdir(".homebrew-backup-", source.dirname.to_s))
        # A read-only directory can only be renamed within the same parent without sudo.
        backup = target.lstat.directory? ? backup_dir : backup_dir.join(target.basename)
        copied = false
        begin
          command.run!("/bin/cp", args: backup_copy_args(target, backup), sudo: nil)
          copied = true
          delete(target, force:, successor:, command:)
          source.unlink if linked
          backup.rename(source.to_s)
        rescue => e
          begin
            # A recursive removal can fail after deleting some files. Restore just the missing ones.
            if copied && !target.symlink?
              command.run!("/bin/cp", args: ["-n", *backup_copy_args(backup, target)], sudo: nil)
            end
            File.symlink(target, source) if linked && !Utils.path_occupied?(source)
            Utils.gain_permissions_remove(backup_dir, command:)
          rescue => rollback_error
            opoo "Could not roll back the backup at '#{backup}': #{rollback_error}"
          end
          raise e
        end
        backup_dir.rmdir if backup != backup_dir
      end

      sig {
        params(
          target:    Pathname,
          force:     T::Boolean,
          successor: T.nilable(Cask),
          command:   T.class_of(SystemCommand),
        ).void
      }
      def delete(target, force: false, successor: nil, command: SystemCommand)
        ohai "Removing #{self.class.english_name} '#{target}'"
        if undeletable?(target)
          raise CaskError, "Cannot remove #{target}: " \
                           "it is a standard macOS path or its parent directory is not writable."
        end

        return unless Utils.path_occupied?(target)

        if target.directory? && matching_artifact?(successor) && Quarantine.app_management_permissions_granted?(
          app: target, command:,
        )
          # If an app folder is deleted, macOS considers the app uninstalled and removes some data.
          # Remove only the contents to handle this case.
          target.children.each do |child|
            Utils.gain_permissions_remove(child, command:)
          end
        else
          Utils.gain_permissions_remove(target, command:)
        end
      rescue Errno::EACCES, Errno::EPERM, ErrorDuringExecution => e
        if e.is_a?(ErrorDuringExecution)
          raise unless e.cmd.include?("/bin/rm")
          raise unless e.stderr.match?(/^rm: .*: (?:Operation not permitted|Permission denied)$/)
        end

        if is_a?(App) && OnSystem.os_condition_met?(:ventura, :or_newer)
          Quarantine.check_app_management_permissions!(app: target, command:, action: "remove")
        end
        raise
      end

      sig { params(target: Pathname).returns(T::Boolean) }
      def undeletable?(target)
        !target.parent.writable?
      end
    end
  end
end
