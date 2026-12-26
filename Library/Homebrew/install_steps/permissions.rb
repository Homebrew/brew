# typed: strict
# frozen_string_literal: true

module Homebrew
  module InstallSteps
    class Runner
      sig { params(steps: Steps, phase: Symbol).returns(T::Array[Pathname]) }
      def sandbox_write_paths(steps, phase: :install)
        DSL.normalise_steps(steps).flat_map do |step|
          if phase == :uninstall
            next [] if step["type"] != "symlink" || step["uninstall"] != true

            next [resolve_step_path(step, "target").parent]
          end

          install_write_paths(step)
        end.uniq
      end

      # Include optional elevation when routing steps out of the sandbox.
      sig { params(steps: Steps, include_optional: T::Boolean).returns(T::Boolean) }
      def sudo_required?(steps, include_optional: true)
        DSL.normalise_steps(steps).any? do |step|
          step["sudo"] == true || step["type"] == "delete_keychain_certificate" ||
            (include_optional && (step["sudo"] == "if_needed" || step["type"] == "set_ownership"))
        end
      end

      private

      sig { params(step: Step).returns(T::Array[Pathname]) }
      def install_write_paths(step)
        case step.fetch("type")
        when "mkdir_p"
          path = resolve_step_path(step, "path")
          [path.parent.directory? ? path : path.parent]
        when "mkdir", "touch", "write"
          [resolve_step_path(step, "path").parent]
        when "move"
          [resolve_step_path(step, "source").parent, resolve_step_path(step, "target").parent]
        when "move_children", "move_contents"
          [resolve_step_path(step, "source"), resolve_step_path(step, "target")]
        when "copy", "symlink"
          [resolve_step_path(step, "target").parent]
        when "remove"
          step_paths(step, "paths").flat_map { |path| expand_path_glob(path) }.map(&:parent)
        when "inreplace", "change_dylib_id"
          inreplace = step["type"] == "inreplace"
          path = resolve_step_path(step, inreplace ? "path" : "source")
          [path.exist? ? path : path.parent]
        when "link_dir", "link_children"
          [resolve_step_path(step, "target")]
        when "run"
          paths = []
          paths << resolve_step_path(step, "stdout_path").parent if step.key?("stdout_path")
          if step.key?("writable_paths")
            paths.concat(step_paths(step, "writable_paths").map do |path|
              resolve_path(path)
            end)
          end
          paths
        when "set_permissions", "set_ownership"
          existing_step_paths(step)
        else
          []
        end
      end

      sig { params(path: Pathname).returns(T.nilable(Pathname)) }
      def temporary_backup_marker(path)
        temporary = context_value(:temp)
        return unless temporary

        directory = Pathname(temporary.to_s).expand_path
        path = path.expand_path
        return unless path.ascend.include?(directory)

        directory/".homebrew-backups"/Digest::SHA256.hexdigest(path.to_s)
      end

      sig { params(step: Step).void }
      def run_set_permissions(step)
        paths = existing_step_paths(step)
        return if paths.empty?

        args = []
        args << "-R" if step["non_recursive"] != true
        @command.run!("chmod", args: [*args, "--", step_string(step, "permissions"), *paths], sudo: false)
      end

      sig { params(step: Step).void }
      def run_set_ownership(step)
        require "cask/quarantine"
        require "utils/user"

        paths = existing_step_paths(step)
        return if paths.empty?

        paths.each do |path|
          ::Cask::Quarantine.check_app_management_permissions!(app: path, command: @command,
                                                               action: "change the ownership of")
        end

        ohai "Changing ownership of paths required by #{@context}..."
        args = []
        args << "-R" if step["non_recursive"] != true
        owner = step["user"] || ::User.current
        group = step["group"] || "staff"
        @command.run!("chown", args: [*args, "--", "#{owner}:#{group}", *paths], sudo: nil)
      end
    end
  end
end
