# typed: strict
# frozen_string_literal: true

module Cask
  module Artifact
    class AbstractUninstall
      private

      sig { params(paths: T.any(Pathname, String), command: T.class_of(SystemCommand), _kwargs: T.anything).void }
      def uninstall_delete(*paths, command:, **_kwargs)
        heading_printed = T.let(false, T::Boolean)
        each_resolved_path(:delete, paths) do |path, resolved_paths|
          next if resolved_paths.empty?

          unless heading_printed
            ohai "Removing files:"
            heading_printed = true
          end

          puts path
          command.run!(
            "/usr/bin/xargs",
            args:  ["-0", "--", "/bin/rm", "-r", "-f", "--"],
            input: resolved_paths.join("\0"),
            sudo:  true,
          )
        end
      end

      sig {
        params(
          paths:   T.any(Pathname, String),
          command: T.nilable(T.class_of(SystemCommand)),
          _kwargs: T.anything,
        ).void
      }
      def uninstall_trash(*paths, command: nil, **_kwargs)
        return if paths.empty?

        resolved_paths = each_resolved_path(:trash, paths).to_a

        ohai "Trashing files:", resolved_paths.map(&:first)
        trash_paths(*resolved_paths.flat_map(&:last), command:)
      end

      sig {
        params(paths: Pathname, command: T.nilable(T.class_of(SystemCommand)))
          .returns(T.nilable([T::Array[String], T::Array[String]]))
      }
      def trash_paths(*paths, command: nil)
        return if paths.empty?

        trashed, untrashable = ::Cask::Utils::Trash.trash(*paths, command:)

        return trashed, untrashable if untrashable.empty?

        opoo "The following files could not be trashed, please do so manually:"
        $stderr.puts untrashable

        [trashed, untrashable]
      end

      sig { params(directories: T::Array[Pathname], command: T.class_of(SystemCommand)).returns(T::Boolean) }
      def recursive_rmdir(directories, command:)
        directories.all? do |resolved_path|
          puts resolved_path.sub(Dir.home, "~")
          next false if resolved_path.symlink?

          if resolved_path.readable?
            children = resolved_path.children

            next false unless only_directories_and_ds_store?(children)
          else
            lines = command.run!("/bin/ls", args: ["-A", "-F", "--", resolved_path], sudo: true, print_stderr: false)
                           .stdout
                           .lines
                           .map(&:chomp)
                           .flat_map(&:chomp)

            # Using `-F` above outputs directories ending with `/`.
            next false unless lines.all? { |l| l.end_with?("/") || l == ".DS_Store" }

            children = lines.map { |l| resolved_path/l.delete_suffix("/") }
          end

          # Directory counts as empty if it only contains a `.DS_Store`.
          if children.include?(ds_store = resolved_path/".DS_Store")
            Utils.gain_permissions_remove(ds_store, command:)
            children.delete(ds_store)
          end

          next false unless recursive_rmdir(children, command:)

          begin
            Utils.gain_permissions_rmdir(resolved_path, command:)
          rescue Errno::ENOTEMPTY, ErrorDuringExecution
            next false
          end

          true
        end
      end

      sig { params(children: T::Array[Pathname]).returns(T::Boolean) }
      def only_directories_and_ds_store?(children)
        children.all? { |child| child.directory? || child.basename.to_s == ".DS_Store" }
      end

      sig {
        params(
          directories: T.any(Pathname, String),
          command:     T.class_of(SystemCommand),
          _kwargs:     T.anything,
        ).void
      }
      def uninstall_rmdir(*directories, command:, **_kwargs)
        return if directories.empty?

        ohai "Removing directories if empty:"

        each_resolved_path(:rmdir, directories) do |_path, resolved_paths|
          next unless resolved_paths.all?(&:directory?)

          recursive_rmdir(resolved_paths, command:)
        end
      end

      sig { params(target: Pathname).returns(T::Boolean) }
      def undeletable?(target)
        !target.parent.writable?
      end
    end
  end
end
