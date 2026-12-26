# typed: strict
# frozen_string_literal: true

module Cask
  module Artifact
    class AppImage
      private

      sig {
        params(desktop_file: DesktopFileParser, embedded_desktop_file: Pathname, extract_root: Pathname,
               command: T.class_of(SystemCommand))
          .void
      }
      def install_icon(desktop_file, embedded_desktop_file, extract_root, command:)
        # The AppImage spec puts the icon `Icon` names at the root of the image.
        # A path would point outside it, usually to the developer's machine.
        icon_name = desktop_file.get("Icon").to_s
        if icon_name.present? && icon_name.exclude?("/")
          embedded_icon = extract_from_appimage("#{icon_name}.*", extract_root:, command:).find do |path|
            path.file? && DESKTOP_ENTRY_ICON_EXTENSIONS.include?(path.extname)
          end
          icon_extension = embedded_icon&.extname
        end
        # Fall back to the spec's `.DirIcon`, the only icon in e.g. cask vscodium,
        # typed by its contents as it has no extension.
        embedded_icon ||= extract_from_appimage(".DirIcon", extract_root:, command:).find(&:file?)
        icon_extension ||= case embedded_icon&.binread(DESKTOP_ENTRY_ICON_HEADER_BYTES)
        when /\A\x89PNG/n then ".png"
        when /<svg/ then ".svg"
        when %r{\A/\* XPM \*/} then ".xpm"
        end
        return if !embedded_icon || !icon_extension

        # Name it after the entry, as `Icon` may be a path.
        icon = cask.staged_path/"#{embedded_desktop_file.basename(".desktop")}#{icon_extension}"
        FileUtils.cp embedded_icon, icon
        desktop_file.update("Icon") { icon.to_s }
      end

      DESKTOP_ENTRY_ICON_EXTENSIONS = %w[.svg .png .xpm].freeze
      private_constant :DESKTOP_ENTRY_ICON_EXTENSIONS

      # Far larger than any real desktop entry.
      DESKTOP_ENTRY_MAX_BYTES = T.let(64 * 1024, Integer)
      private_constant :DESKTOP_ENTRY_MAX_BYTES

      # Enough of an extensionless `.DirIcon` to find an SVG's `<svg` tag.
      DESKTOP_ENTRY_ICON_HEADER_BYTES = 1024
      private_constant :DESKTOP_ENTRY_ICON_HEADER_BYTES

      # Rebuild `desktop_entry_dir`'s mimetype cache, but only if there is one
      sig { params(desktop_entry_dir: Pathname, command: T.class_of(SystemCommand)).void }
      def update_mime_info_cache(desktop_entry_dir, command:)
        return unless (desktop_entry_dir/"mimeinfo.cache").exist?
        return unless (update_desktop_database = which("update-desktop-database"))

        command.run(update_desktop_database, args: [desktop_entry_dir], print_stderr: false)
      end

      sig { params(path: Pathname, command: T.class_of(SystemCommand)).void }
      def make_executable(path, command:)
        return if path.executable?

        if path.writable?
          FileUtils.chmod "+x", path
        else
          command.run!("chmod", args: ["+x", path], sudo: nil)
        end
      end

      # Extract the AppImage's top-level files and directories matching `pattern`
      # into `extract_root`, following top-level symlinks
      # (e.g. `app.desktop -> usr/share/...`) that `--appimage-extract` leaves dangling.
      # Callers check for the file type they need.
      sig { params(pattern: String, extract_root: Pathname, command: T.class_of(SystemCommand)).returns(T::Array[Pathname]) }
      def extract_from_appimage(pattern, extract_root:, command:)
        command.run(source, args: ["--appimage-extract", pattern], chdir: extract_root.dirname, print_stderr: false)

        extract_root.glob(pattern).sort.filter_map do |path|
          next path unless path.symlink?

          link = path.readlink.cleanpath
          # Skip any links that seem to point outside the image itself
          # They sometimes point to the developer's machine
          next if link.absolute? || link.descend.first.to_s == ".."

          command.run(source, args:         ["--appimage-extract", link.to_s],
                              chdir:        extract_root.dirname,
                              print_stderr: false)
          resolved_path = extract_root/link
          resolved_path if resolved_path.exist? && !resolved_path.symlink?
        end
      end
    end
  end
end
