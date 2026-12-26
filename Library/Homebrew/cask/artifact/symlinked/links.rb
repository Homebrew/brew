# typed: strict
# frozen_string_literal: true

module Cask
  module Artifact
    class Symlinked
      private

      sig {
        overridable.params(
          force:     T::Boolean,
          adopt:     T::Boolean,
          overwrite: T::Boolean,
          dry_run:   T::Boolean,
          command:   T.class_of(SystemCommand),
        ).void
      }
      def link(force: false, adopt: false, overwrite: false, dry_run: false, command: SystemCommand)
        if !dry_run && !source.exist?
          raise CaskError,
                "It seems the #{self.class.link_type_english_name.downcase} " \
                "source '#{source}' is not there."
        end

        message = "It seems there is already #{self.class.english_article} " \
                  "#{self.class.english_name} at '#{target}'"
        case link_action(force:, adopt:, overwrite:)
        when :overwrite
          if dry_run
            puts target
            return
          end

          opoo "#{message}; overwriting."
          Utils.gain_permissions_remove(target, command:)
        when :already_linked
          ohai "#{self.class.english_name} '#{source.basename}' is already linked to '#{target}'" unless dry_run
          return
        when :skip_formula
          opoo "#{message} from formula #{conflicting_formula}; skipping link."
          return
        when :conflict
          raise CaskError, "#{message}."
        end

        if dry_run
          # `ln --force` also replaces broken symlinks.
          puts target if !overwrite || target.symlink?
          return
        end

        ohai "Linking #{self.class.english_name} '#{source.basename}' to '#{target}'"
        create_filesystem_link(command)
      end

      sig { params(dry_run: T::Boolean, command: T.class_of(SystemCommand)).void }
      def unlink(dry_run: false, command: SystemCommand)
        return unless target.symlink?

        if (formula = conflicting_formula)
          odebug "#{target} is from formula #{formula}; skipping unlink."
          return
        end

        if dry_run
          puts target
          return
        end

        ohai "Unlinking #{self.class.english_name} '#{target}'"
        Utils.gain_permissions_remove(target, command:)
      end

      sig { params(command: T.class_of(SystemCommand)).void }
      def create_filesystem_link(command)
        Utils.gain_permissions_mkpath(target.dirname, command:)

        command.run! "/bin/ln", args: ["-n", "-f", "-s", "--", source, target],
                                sudo: nil
      end

      # Check if the target file is a symlink that originates from a formula
      # with the same name as this cask, indicating a potential conflict
      sig { returns(T.nilable(String)) }
      def conflicting_formula
        if target.symlink? && target.exist? &&
           (match = target.realpath.to_s.match(%r{^#{HOMEBREW_CELLAR}/(?<formula>[^/]+)/}o))
          match[:formula]
        end
      rescue => e
        # If we can't determine the realpath or any other error occurs,
        # don't treat it as a conflicting formula file
        odebug "Error checking for conflicting formula file: #{e}"
        nil
      end
    end
  end
end
