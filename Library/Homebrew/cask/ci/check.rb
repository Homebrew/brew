# typed: strict
# frozen_string_literal: true

require "cask/artifact/uninstall"
require "cask/pkg"
require "system_command"
require "utils/formatter"

module Cask
  module CI
    # Captures and compares system state around Cask installation tests.
    module Check
      extend SystemCommand::Mixin

      Snapshot = T.type_alias { T::Hash[Symbol, T::Array[String]] }

      APPLE_LAUNCHJOBS_REGEX = /\A(?:application\.)?com\.apple\.
        (AppStore|helpviewer|installer|mail|MobileSMS|Music|Preview|Safari|shortcuts|
         systemevents|systempreferences|Terminal|TextEdit)
        (?:\.|$)/x
      private_constant :APPLE_LAUNCHJOBS_REGEX

      GOOGLE_LAUNCHJOBS_REGEX = /com\.google\.(keystone|GoogleUpdater)/
      private_constant :GOOGLE_LAUNCHJOBS_REGEX

      checks = {
        installed_apps:       lambda {
          ["/Applications", File.expand_path("~/Applications")]
            .flat_map { |dir| (0..5).map { |i| "/*" * i }.flat_map { |glob| Dir["#{dir}#{glob}.app"] } }
        },
        installed_kexts:      lambda {
          system_command!("/usr/sbin/kextstat", args: ["-kl"], print_stderr: false)
            .stdout
            .lines
            .map do |line|
              identifier = line.match(/^.{52}([^\s]+)/)&.[](1)
              raise "Unexpected kextstat output: #{line}" unless identifier

              identifier
            end
          .grep_v(/^com\.apple\./)
        },
        installed_pkgs:       lambda {
          Pathname("/var/db/receipts")
            .children
            .grep(/\.plist$/)
            .map { |path| path.basename.to_s.sub(/\.plist$/, "") }
            .grep_v(/^com\.google(?:\.pkg)?\.Keystone/i)
        },
        installed_launchjobs: lambda {
          format_launchjob = lambda { |file|
            name = file.basename(".plist").to_s

            result = system_command "plutil", args: ["-convert", "xml1", "-o", "-", "--", file], sudo: true
            return name unless result.success?

            label = result.plist["Label"]
            if name == label
              name
            else
              "#{name} (#{label})"
            end
          }

          [
            "~/Library/LaunchAgents",
            "~/Library/LaunchDaemons",
            "/Library/LaunchAgents",
            "/Library/LaunchDaemons",
          ].map { |path| Pathname(path).expand_path }
           .select(&:directory?)
           .flat_map(&:children)
           .grep_v(GOOGLE_LAUNCHJOBS_REGEX)
           .select { |child| child.extname == ".plist" }
           .select(&:exist?)
           .map(&format_launchjob)
        },
        loaded_launchjobs:    lambda {
          launchctl = lambda do |sudo|
            system_command!("/bin/launchctl", args: ["list"], print_stderr: false, sudo:)
              .stdout
              .lines
              .drop(1)
              .grep_v(APPLE_LAUNCHJOBS_REGEX)
              .grep_v(GOOGLE_LAUNCHJOBS_REGEX)
          end

          [false, true]
            .flat_map(&launchctl)
            .map { |line| line.split(/\s+/).fetch(2) }
            .grep_v(/^com\.apple\./)
            .grep_v(GOOGLE_LAUNCHJOBS_REGEX)
        },
      }
      CHECKS = T.let(checks.freeze, T::Hash[Symbol, T.proc.returns(T::Array[String])])
      private_constant :CHECKS

      sig { returns(Snapshot) }
      def self.all
        CHECKS.transform_values(&:call)
      end

      sig { params(before: Snapshot, after: Snapshot, cask: ::Cask::Cask).returns(T::Array[String]) }
      def self.errors(before, after, cask:)
        uninstall_artifact = cask.artifacts.find { |artifact| artifact.is_a?(::Cask::Artifact::Uninstall) }
        uninstall_directives = if uninstall_artifact.is_a?(::Cask::Artifact::Uninstall)
          uninstall_artifact.directives
        else
          {}
        end

        added = CHECKS.keys.to_h { |name| [name, (after.fetch(name) - before.fetch(name)).sort.uniq] }
        pkg_files = added.fetch(:installed_pkgs).flat_map { |id| ::Cask::Pkg.new(id).pkgutil_bom_all.map(&:to_s) }

        running_apps = added.fetch(:loaded_launchjobs)
                            .grep(/\.\d+\z/)
                            .grep_v(APPLE_LAUNCHJOBS_REGEX)
                            .grep_v(GOOGLE_LAUNCHJOBS_REGEX)
                            .map { |id| id.sub(/\A(?:application\.)?(.*?)(?:\.\d+){0,2}\z/, '\1') }
        missing_running_apps = reject_matching(running_apps, uninstall_directives[:quit])

        # Some applications may launch a browser session after install.
        # Skip Firefox, unless the cask is a Firefox cask.
        missing_running_apps.delete("org.mozilla.firefox") unless cask.token.include?("firefox")

        [
          uninstall_error(added.fetch(:installed_apps) - pkg_files, "applications are still installed", :delete),
          uninstall_error(
            added.fetch(:installed_kexts).grep_v(/^com\.(softraid\.driver\.SoftRAID|highpoint-tech\.kext\.*)/),
            "kernel extensions are still installed", :kext
          ),
          uninstall_error(
            added.fetch(:installed_pkgs).grep_v(/^com\.logi\.installer\.pluginservice\.package/i),
            "packages are still installed", :pkgutil
          ),
          uninstall_error(added.fetch(:installed_launchjobs), "launch jobs are still installed", :launchctl),
          uninstall_error(missing_running_apps, "applications are still running", :quit),
          uninstall_error(
            reject_matching(added.fetch(:loaded_launchjobs).grep_v(/\.\d+\z/), uninstall_directives[:launchctl],
                            anchored: false, ignore_case: false),
            "launch jobs were not unloaded", :launchctl
          ),
        ].compact
      end

      sig { params(items: T::Array[String], message: String, directive: Symbol).returns(T.nilable(String)) }
      def self.uninstall_error(items, message, directive)
        return if items.empty?

        "Some #{message}, add them to #{Formatter.identifier("uninstall #{directive}:")}\n#{items.join("\n")}"
      end
      private_class_method :uninstall_error

      # Match `*` wildcards as `Cask::Artifact::AbstractUninstall` resolves them:
      # `quit:` anchors and ignores case, `launchctl:` does neither.
      sig {
        params(
          ids:         T::Array[String],
          directives:  Object,
          anchored:    T::Boolean,
          ignore_case: T::Boolean,
        ).returns(T::Array[String])
      }
      def self.reject_matching(ids, directives, anchored: true, ignore_case: true)
        patterns = Array(directives).map do |directive|
          directive = directive.to_s
          source = Regexp.escape(directive).gsub("\\*", ".*")
          source = "\\A#{source}\\z" if anchored || directive.exclude?("*")
          Regexp.new(source, ignore_case ? Regexp::IGNORECASE : nil)
        end
        ids.reject { |id| patterns.any? { |pattern| pattern.match?(id) } }
      end
    end
  end
end
