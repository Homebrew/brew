# typed: strict
# frozen_string_literal: true

require "cask/artifact/relocated"

module Cask
  module Artifact
    # Superclass for all artifacts which are installed by symlinking them to the target location.
    class Symlinked < Relocated
      sig { returns(String) }
      def self.link_type_english_name
        "Symlink"
      end

      sig { returns(String) }
      def self.english_description
        "#{english_name} #{link_type_english_name}s"
      end

      sig {
        params(
          adopt:        T::Boolean,
          auto_updates: T.nilable(T::Boolean),
          force:        T::Boolean,
          verbose:      T::Boolean,
          predecessor:  T.nilable(Cask),
          overwrite:    T::Boolean,
          dry_run:      T::Boolean,
          command:      T.class_of(SystemCommand),
        ).void
      }
      def install_phase(adopt: false, auto_updates: false, force: false, verbose: false, predecessor: nil,
                        overwrite: false, dry_run: false, command: SystemCommand)
        link(force:, adopt:, overwrite:, dry_run:, command:)
      end

      sig {
        params(
          skip:      T::Boolean,
          force:     T::Boolean,
          verbose:   T::Boolean,
          successor: T.nilable(Cask),
          upgrade:   T::Boolean,
          reinstall: T::Boolean,
          dry_run:   T::Boolean,
          command:   T.class_of(SystemCommand),
        ).void
      }
      def uninstall_phase(skip: false, force: false, verbose: false, successor: nil, upgrade: false,
                          reinstall: false, dry_run: false, command: SystemCommand)
        unlink(dry_run:, command:)
      end

      sig { returns(String) }
      def summarize_installed
        if target.symlink? && target.exist? && target.readlink.exist?
          "#{printable_target} -> #{target.readlink} (#{target.readlink.abv})"
        else
          string = if target.symlink?
            "#{printable_target} -> #{target.readlink}"
          else
            printable_target
          end

          Formatter.error(string, label: "Broken Link")
        end
      end

      # Whether the target is this cask's symlink, even if the source has since gone.
      sig { returns(T::Boolean) }
      def target_links_to_source?
        target.symlink? && (target.readlink == source || target.realpath == source.realpath)
      rescue => e
        odebug "Error checking whether #{target} links to #{source}: #{e}"
        false
      end

      # What linking would do to the current target without changing anything:
      # `:link`, `:overwrite`, `:already_linked`, `:skip_formula` or `:conflict`.
      sig { params(force: T::Boolean, adopt: T::Boolean, overwrite: T::Boolean).returns(Symbol) }
      def link_action(force: false, adopt: false, overwrite: false)
        return :link unless target.exist?

        if overwrite ||
           ((force || adopt) && target.symlink? &&
            (target_links_to_source? || target.realpath.to_s.start_with?("#{cask.caskroom_path}/")))
          :overwrite
        elsif target_links_to_source?
          :already_linked
        elsif conflicting_formula
          :skip_formula
        else
          :conflict
        end
      end
    end

    require_relative "symlinked/links"
  end
end

require "extend/os/cask/artifact/symlinked"
