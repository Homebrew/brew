# typed: strict
# frozen_string_literal: true

require "cask/artifact/relocated"
require "cask/quarantine"

module Cask
  module Artifact
    # Superclass for all artifacts that are installed by moving them to the target location.
    class Moved < Relocated
      sig { returns(String) }
      def self.english_description
        "#{english_name}s"
      end

      # Whether installation adopted an existing target.
      sig { returns(T::Boolean) }
      def adopted? = @adopted == true

      # Decide how to handle the target without changing it. Adoption may still require a source comparison.
      sig { params(adopt: T::Boolean, predecessor: T.nilable(Cask)).returns(Symbol) }
      def move_action(adopt: false, predecessor: nil)
        return :move unless Utils.path_occupied?(target)

        # An upgrade may have removed the directory contents but left the directory itself.
        if predecessor && target.directory? && target.children.empty? && matching_artifact?(predecessor)
          return source.directory? ? :move : :remove_empty_directory
        end

        adopt ? :adopt : :conflict
      end

      sig {
        overridable.params(
          adopt:        T::Boolean,
          auto_updates: T.nilable(T::Boolean),
          force:        T::Boolean,
          verbose:      T::Boolean,
          predecessor:  T.nilable(Cask),
          successor:    T.nilable(Cask),
          reinstall:    T::Boolean,
          command:      T.class_of(SystemCommand),
        ).void
      }
      def install_phase(adopt: false, auto_updates: false, force: false, verbose: false, predecessor: nil,
                        successor: nil, reinstall: false, command: SystemCommand)
        @adopted = T.let(false, T.nilable(T::Boolean))
        move(adopt:, auto_updates:, force:, verbose:, predecessor:, successor:, reinstall:, command:)
      end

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

      sig { returns(String) }
      def summarize_installed
        if target.exist?
          "#{printable_target} (#{target.abv})"
        else
          Formatter.error(printable_target, label: "Missing #{self.class.english_name}")
        end
      end

      sig { overridable.params(target: Pathname, source: Pathname).returns(T::Array[T.any(String, Pathname)]) }
      def backup_copy_args(target, source)
        # Preserve extended attributes and merge directory contents if cp retries with sudo.
        ["-pR", target.lstat.directory? ? "#{target}/." : target, source]
      end

      private

      sig {
        params(
          adopt:        T::Boolean,
          auto_updates: T.nilable(T::Boolean),
          force:        T::Boolean,
          verbose:      T::Boolean,
          predecessor:  T.nilable(Cask),
          successor:    T.nilable(Cask),
          reinstall:    T::Boolean,
          command:      T.class_of(SystemCommand),
        ).returns(T.nilable(SystemCommand::Result))
      }
      def move(adopt: false, auto_updates: false, force: false, verbose: false, predecessor: nil, successor: nil,
               reinstall: false, command: SystemCommand)
        unless source.exist?
          raise CaskError, "It seems the #{self.class.english_name} source '#{source}' is not there."
        end

        case move_action(adopt:, predecessor:)
        when :remove_empty_directory
          if target.parent.writable? && !force
            target.rmdir
          else
            Utils.gain_permissions_remove(target, command:)
          end
        when :adopt
          ohai "Adopting existing #{self.class.english_name} at '#{target}'"

          if !auto_updates && !matching_source?(command, verbose:)
            raise CaskError,
                  "It seems the existing #{self.class.english_name} is different from " \
                  "the one being installed."
          end

          # Remove the source as we don't need to move it to the target location
          FileUtils.rm_r(source)
          @adopted = true

          return post_move(command)
        when :conflict
          message = "It seems there is already #{self.class.english_article} " \
                    "#{self.class.english_name} at '#{target}'"
          raise CaskError, "#{message}." unless force

          opoo "#{message}; overwriting."
          delete(target, force:, successor:, command:)
        end

        move_source(command:)

        post_move(command)
      end

      sig { params(command: T.class_of(SystemCommand)).void }
      def move_source(command:)
        ohai "Moving #{self.class.english_name} '#{source.basename}' to '#{target}'"

        Utils.gain_permissions_mkpath(target.dirname, command:) unless target.dirname.exist?

        if target.directory? && Quarantine.app_management_permissions_granted?(app: target, command:)
          if target.writable?
            source.children.each { |child| FileUtils.move(child, target/child.basename) }
          else
            command.run!("/bin/cp", args: ["-pR", *source.children, target],
                                    sudo: nil)
          end
          Quarantine.copy_xattrs(source, target, command:)
          FileUtils.rm_r(source)
        elsif target.dirname.writable?
          FileUtils.move(source, target)
        else
          # default sudo user isn't necessarily able to write to Homebrew's locations
          # e.g. with runas_default set in the sudoers (5) file.
          command.run!("/bin/cp", args: ["-pR", source, target], sudo: nil)
          FileUtils.rm_r(source)
        end
      end

      sig { params(command: T.class_of(SystemCommand), verbose: T::Boolean).returns(T::Boolean) }
      def matching_source?(command, verbose:)
        source_plist = Pathname("#{source}/Contents/Info.plist")
        target_plist = Pathname("#{target}/Contents/Info.plist")
        if source_plist.size? &&
           (source_bundle_version = Homebrew::BundleVersion.from_info_plist(source_plist)) &&
           target_plist.size? &&
           (target_bundle_version = Homebrew::BundleVersion.from_info_plist(target_plist))
          [
            ["short version", source_bundle_version.short_version, target_bundle_version.short_version],
            ["version", source_bundle_version.version, target_bundle_version.version],
          ].all? do |version_type, source_version, target_version|
            next true if source_version == target_version

            onoe "The bundle #{version_type} of #{source} is #{source_version} but " \
                 "is #{target_version} for #{target}!"
            false
          end
        else
          command.run(
            "/usr/bin/diff",
            args:         ["--recursive", "--brief", source, target],
            verbose:,
            print_stdout: verbose,
          ).success?
        end
      end

      # Performs any actions necessary after the source has been moved to the target location.
      sig { params(command: T.class_of(SystemCommand)).returns(T.nilable(SystemCommand::Result)) }
      def post_move(command)
        FileUtils.ln_sf target, source

        add_altname_metadata(target, source.basename, command:)
      end

      sig { params(cask: T.nilable(Cask)).returns(T::Boolean) }
      def matching_artifact?(cask)
        return false unless cask

        cask.artifacts.any? do |a|
          a.instance_of?(self.class) && instance_of?(a.class) && a.target == target
        end
      end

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
        # Keep the same parent, as renaming a directory to another one always needs write access to it.
        backup = target.lstat.directory? ? backup_dir : backup_dir.join(target.basename)
        copied = false
        begin
          command.run!("/bin/cp", args: backup_copy_args(target, backup), sudo: nil)
          copied = true
          delete(target, force:, successor:, command:)
          source.unlink if linked
          rename_backup(backup, command:)
        rescue => e
          rollback_backup(backup, backup_dir, copied:, linked:, command:)
          raise e
        end
        backup_dir.rmdir if backup != backup_dir
      end

      # Before macOS 26.4, renaming a directory needs write access to it, even within the same parent.
      sig { params(backup: Pathname, command: T.class_of(SystemCommand)).void }
      def rename_backup(backup, command:)
        stat = backup.lstat
        original_mode = stat.mode if stat.directory? && stat.owned? && !stat.writable?
        backup.chmod(original_mode | 0200) if original_mode
        backup.rename(source.to_s)
      rescue Errno::EACCES
        # The backup belongs to another user if `cp` needed sudo to copy their app.
        command.run!("/bin/mv", args: [backup, source], sudo: true)
      ensure
        (source.exist? ? source : backup).chmod(original_mode) if original_mode
      end

      sig {
        params(
          backup:     Pathname,
          backup_dir: Pathname,
          copied:     T::Boolean,
          linked:     T::Boolean,
          command:    T.class_of(SystemCommand),
        ).void
      }
      def rollback_backup(backup, backup_dir, copied:, linked:, command:)
        # A recursive removal can fail after deleting some files. Restore just the missing ones.
        if copied && !target.symlink?
          result = command.run("/bin/cp", args: ["-n", *backup_copy_args(backup, target)], sudo: nil)
          # On macOS, `cp -n` silently exits with status 1 when it skips existing files.
          result.assert_success! if result.exit_status != 1 || !result.stderr.empty?
        end
        File.symlink(target, source) if linked && !Utils.path_occupied?(source)
        Utils.gain_permissions_remove(backup_dir, command:)
      rescue => e
        opoo "Could not roll back the backup at '#{backup}': #{e}"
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

require "extend/os/cask/artifact/moved"
