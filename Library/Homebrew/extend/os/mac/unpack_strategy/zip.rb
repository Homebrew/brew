# typed: strict
# frozen_string_literal: true

require "system_command"

module UnpackStrategy
  class Zip
    module MacOSZipExtension
      extend T::Helpers

      requires_ancestor { UnpackStrategy }

      sig { params(to: Pathname, basename: Pathname, verbose: T::Boolean).void }
      def extract_to_staging(to:, basename:, verbose:)
        # Publish the extracted tree on the staging volume so a second worker
        # does not need to reopen or move individual installer files.
        to.dirname.mkpath
        Dir.mktmpdir("cask-installer", to.dirname.to_s) do |tmpdir|
          contents = Pathname(tmpdir)/"contents"
          if (nested = extract_for_nesting(to: contents, basename:, verbose:))
            nested.extract_nestedly(to:, verbose:)
          else
            # Keep the mode, ACL and other metadata of a fresh staging directory.
            to.mkdir
            Sandbox.capture("/bin/cp", args: ["-pR", "#{to}/.", contents],
                                       read_paths: [to], write_paths: [Pathname(tmpdir)])
            # Only a directory can replace the empty directory we created.
            File.rename(contents, to)
          end
        end
      end

      private

      sig { params(unpack_dir: Pathname, basename: Pathname, verbose: T::Boolean).void }
      def extract_to_dir(unpack_dir, basename:, verbose:)
        with_env(TZ: "UTC") do
          if merge_xattrs && path.zipinfo.grep(/(^__MACOSX|\._)/).any?
            # We use ditto directly, because dot_clean has issues if the __MACOSX
            # folder has incorrect permissions.
            # (Also, Homebrew's ZIP artifact automatically deletes this folder.)
            return system_command! "ditto",
                                   args:         ["-x", "-k", path, unpack_dir],
                                   verbose:,
                                   print_stderr: false
          end

          result = begin
            T.let(super, T.nilable(SystemCommand::Result))
          rescue ErrorDuringExecution => e
            raise unless e.stderr.include?("End-of-central-directory signature not found.")

            system_command!("ditto",
                            args:    ["-x", "-k", path, unpack_dir],
                            verbose:)
            nil
          end

          return if result.blank?

          volumes = result.stderr
                          .chomp
                          .split("\n")
                          .filter_map { |l| l[/\A   skipping: (.+)  volume label\Z/, 1] }

          return if volumes.empty?

          Dir.mktmpdir("homebrew-zip", HOMEBREW_TEMP) do |tmp_unpack_dir|
            tmp_unpack_dir = Pathname(tmp_unpack_dir)

            # `ditto` keeps Finder attributes intact and does not skip volume labels
            # like `unzip` does, which can prevent disk images from being unzipped.
            system_command!("ditto",
                            args:    ["-x", "-k", path, tmp_unpack_dir],
                            verbose:)

            volumes.each do |volume|
              # Move by basename so a same-named symlink cannot redirect the destination.
              # `Pathname#/` cleans `.` and `..` away, so skip a name that is not a leaf.
              volume_path = tmp_unpack_dir/File.basename(volume)
              next if volume_path.parent != tmp_unpack_dir

              # Across filesystems `FileUtils.mv` copies instead of renaming, and that copy
              # opens the destination, so clear a symlink `unzip` left on the same name.
              destination = unpack_dir/volume_path.basename
              destination.unlink if destination.symlink?

              FileUtils.mv volume_path, unpack_dir, verbose:
            end
          end
        end
      end
    end
    private_constant :MacOSZipExtension

    prepend MacOSZipExtension
  end
end
