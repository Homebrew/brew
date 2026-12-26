# typed: strict
# frozen_string_literal: true

module Cask
  module Artifact
    class Moved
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

        target_occupied = Utils.path_occupied?(target)
        if target_occupied && target.directory? && target.children.empty? && matching_artifact?(predecessor)
          # An upgrade removed the directory contents but left the directory itself (see below).
          unless source.directory?
            if target.parent.writable? && !force
              target.rmdir
            else
              Utils.gain_permissions_remove(target, command:)
            end
          end
        elsif target_occupied && adopt
          ohai "Adopting existing #{self.class.english_name} at '#{target}'"

          unless auto_updates
            source_plist = Pathname("#{source}/Contents/Info.plist")
            target_plist = Pathname("#{target}/Contents/Info.plist")
            same = if source_plist.size? &&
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

            unless same
              raise CaskError,
                    "It seems the existing #{self.class.english_name} is different from " \
                    "the one being installed."
            end
          end

          # Remove the source as we don't need to move it to the target location
          FileUtils.rm_r(source)
          @adopted = true

          return post_move(command)
        elsif target_occupied
          message = "It seems there is already #{self.class.english_article} " \
                    "#{self.class.english_name} at '#{target}'"
          raise CaskError, "#{message}." unless force

          opoo "#{message}; overwriting."
          delete(target, force:, successor:, command:)
        end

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

        post_move(command)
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
    end
  end
end
