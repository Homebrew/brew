# typed: strict
# frozen_string_literal: true

require "utils/text"

require "abstract_command"
require "cask"
require "system_command"

module Homebrew
  module DevCmd
    class GenerateZap < AbstractCommand
      include SystemCommand::Mixin

      cmd_args do
        description <<~EOS
          Generate a `zap` stanza for a cask by scanning the system for associated
          files and directories.

          Accepts a cask token (e.g. `firefox`) or, with `--name`, a raw application
          name string (e.g. `Firefox`). When a cask token is given, the application
          name is resolved from the cask's `app` artifact.

          The target application should have been launched at least once so that
          preference files and caches exist on disk.

          Outputs `trash`, `delete` and `rmdir` directives suitable for pasting
          into a cask definition, or `zap :not_required` if nothing is found.
        EOS

        switch "--name",
               description: "Treat the argument as a raw application name instead of a cask token. " \
                            "Also matches the app's bundle identifier if it is installed in `/Applications`."

        switch "--tap-source",
               description: "Load the selected registered tap source for cask CI.",
               hidden:      true
        conflicts "--name", "--tap-source"

        named_args :cask_or_name, number: 1
      end

      USER_TRASH_PATHS = [
        "Desktop",
        "Documents",
        "Library",
        "Library/Application Scripts",
        "Library/Application Support",
        "Library/Application Support/CrashReporter",
        "Library/Application Support/com.apple.sharedfilelist/" \
        "com.apple.LSSharedFileList.ApplicationRecentDocuments",
        "Library/Caches",
        "Library/Caches/com.apple.helpd/Generated",
        "Library/Caches/com.apple.helpd/SDMHelpData/Other/English/HelpSDMIndexFile",
        "Library/Containers",
        "Library/Cookies",
        "Library/Group Containers",
        "Library/HTTPStorages",
        "Library/Internet Plug-Ins",
        "Library/LaunchAgents",
        "Library/Logs",
        "Library/Logs/DiagnosticReports",
        "Library/PreferencePanes",
        "Library/Preferences",
        "Library/Preferences/ByHost",
        "Library/Saved Application State",
        "Library/WebKit",
        "Music",
      ].freeze

      SYSTEM_DELETE_PATHS = [
        "/Library/Application Support",
        "/Library/Caches",
        "/Library/Frameworks",
        "/Library/LaunchAgents",
        "/Library/LaunchDaemons",
        "/Library/Logs",
        "/Library/PreferencePanes",
        "/Library/Preferences",
        "/Library/PrivilegedHelperTools",
        "/Library/Screen Savers",
        "/Library/ScriptingAdditions",
        "/Library/Services",
        "/Users/Shared",
        "/etc/newsyslog.d",
      ].freeze

      RMDIR_EXCLUSIONS = [
        "Library/Application Support/CrashReporter",
        "Library/Application Support/com.apple.sharedfilelist/" \
        "com.apple.LSSharedFileList.ApplicationRecentDocuments",
        "/Library/Application Support",
        "/Library/Caches",
        "/Library/Preferences",
      ].freeze

      UUID_PATTERN = /[0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12}/i

      # Keep in sync with `RuboCop::Cop::Cask::SharedFilelistGlob`.
      SHARED_FILELIST_PATTERN = /\.sfl\d\z/

      sig { override.void }
      def run
        patterns = if args.name?
          patterns_from_app_paths([Pathname.new("/Applications/#{args.named.fetch(0)}.app")])
        elsif args.tap_source?
          resolve_patterns_from_cask(Cask::CaskLoader.from_tap_path(args.named.fetch(0)))
        else
          resolve_patterns_from_cask(args.named.to_casks.fetch(0))
        end

        ohai "Scanning for files matching #{format_patterns(patterns)}..."

        begin
          trash_paths = scan_directories(USER_TRASH_PATHS, home_relative: true, patterns:) + scan_home_root(patterns)
          delete_paths = scan_directories(SYSTEM_DELETE_PATHS, home_relative: false, patterns:)
        rescue Errno::EACCES, Errno::EPERM => e
          message = "Unable to generate a complete zap stanza: #{e.message}"

          unless Cask::Utils.full_disk_access_enabled?
            message += " Please enable Full Disk Access for your terminal under " \
                       "#{Cask::Utils.privacy_security_preference_pane("Full Disk Access")}."
          end

          odie message
        end

        trash_paths  = glob_shared_filelists(replace_uuids(collapse_to_wildcards(trash_paths)))
        delete_paths = glob_shared_filelists(replace_uuids(collapse_to_wildcards(delete_paths)))

        rmdir_paths = derive_rmdir_candidates(trash_paths + delete_paths)

        if trash_paths.empty? && delete_paths.empty?
          opoo <<~EOS
            No files found matching #{format_patterns(patterns)}.
            Only use `zap :not_required` if the app has been launched at least once.
          EOS
          puts "zap :not_required"
          return
        end

        puts format_stanza(trash: trash_paths, delete: delete_paths, rmdir: rmdir_paths)
      end

      sig {
        params(
          trash:  T::Array[String],
          delete: T::Array[String],
          rmdir:  T::Array[String],
        ).returns(String)
      }
      def format_stanza(trash:, delete:, rmdir:)
        directives = []
        directives << format_directive("trash", trash) unless trash.empty?
        directives << format_directive("delete", delete) unless delete.empty?
        directives << format_directive("rmdir", rmdir) unless rmdir.empty?

        directives.join(",\n")
                  .prepend("zap ")
      end

      private

      sig { params(patterns: T::Array[String]).returns(String) }
      def format_patterns(patterns)
        Utils::Text.to_sentence(patterns.map { |pattern| "\"#{pattern}\"" })
      end

      sig { params(key: String, paths: T::Array[String]).returns(String) }
      def format_directive(key, paths)
        if paths.size == 1
          "#{key}: \"#{paths.first}\""
        else
          items = paths.map { |p| "       \"#{p}\"" }.join(",\n")
          "#{key}: [\n#{items},\n     ]"
        end
      end
    end

    require_relative "generate_zap/discovery"
    require_relative "generate_zap/patterns"
  end
end
