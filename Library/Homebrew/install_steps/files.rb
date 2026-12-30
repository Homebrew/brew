# typed: strict
# frozen_string_literal: true

module Homebrew
  module InstallSteps
    class Runner
      private

      sig { params(step: Step).void }
      def run_file_step(step)
        case step.fetch("type")
        when "mkdir"
          resolve_step_path(step, "path").mkdir
        when "mkdir_p"
          resolve_step_path(step, "path").mkpath
        when "init_data_dir"
          run_init_data_dir(step)
        when "touch"
          path = resolve_step_path(step, "path")
          path.dirname.mkpath
          FileUtils.touch path
        when "move"
          run_move_step(step)
        when "move_children", "move_contents"
          source = resolve_step_path(step, "source")
          target = resolve_step_path(step, "target")
          target.mkpath
          children = source.children.reject { |child| child == target }
          return if children.empty?

          FileUtils.mv children, target
        when "copy"
          run_copy_step(step)
        when "remove"
          run_remove_step(step)
        when "inreplace"
          require "utils/inreplace"

          path = resolve_step_path(step, "path")
          before = expand_template_tokens(step_string(step, "before"))
          after = expand_template_tokens(step_string(step, "after"))
          regexp_options = T.cast(step["regexp_options"], T.nilable(Integer))
          before = Regexp.new(before, regexp_options || 0) if step["regexp"] == true
          Utils::Inreplace.inreplace(path, before, after,
                                     audit_result: step["skip_audit"] != true,
                                     global:       step["first_only"] != true)
        when "link_dir", "link_children", "symlink"
          run_link_step(step)
        when "write"
          content = T.cast(step["content"], T.nilable(String))
          raise ArgumentError, "install step write requires content" if content.nil?

          path = resolve_step_path(step, "path")
          if step["overwrite"] == true || !path.exist?
            path.dirname.mkpath
            path.atomic_write(expand_template_tokens(content))
          end
        else
          # Unreachable: `run_install_step` only passes the step types handled above.
          # simplecov:disable
          raise ArgumentError, "unknown file step: #{step.fetch("type")}"
          # simplecov:enable
        end
      end

      sig { params(step: Step).void }
      def run_copy_step(step)
        source = resolve_step_source(step)
        target = resolve_step_path(step, "target")
        target.dirname.mkpath
        destination = step_destination(source, target)
        overwrite = step["overwrite"] != false
        raise Errno::EEXIST, destination.to_s if destination.exist? && !overwrite

        if step["recursive"] == true
          FileUtils.cp_r source, target, remove_destination: overwrite
        else
          FileUtils.rm_f destination if overwrite && destination.symlink?
          FileUtils.cp source, target
        end
      end

      sig { params(step: Step).void }
      def run_remove_step(step)
        paths = step_paths(step, "paths").flat_map { |path| expand_path_glob(path) }
        if step.key?("symlink_target_contains")
          paths.select! do |path|
            path.symlink? && read_symlink(path, step).to_s.include?(step_string(step, "symlink_target_contains"))
          end
        end
        if step.key?("content_contains")
          paths.select! do |path|
            path.file? && path.readable? && path.read.include?(step_string(step, "content_contains"))
          end
        end
        paths.each do |path|
          if step["sudo"] == true || (step["sudo"] == "if_needed" && !path.dirname.writable?)
            require "cask/utils"
            ::Cask::Utils.gain_permissions_remove(path, command: @command)
          elsif step["recursive"] == true
            FileUtils.rm_rf path
          else
            FileUtils.rm_f path
          end
        end
      end

      sig { params(step: Step).void }
      def run_move_step(step)
        source = resolve_step_source(step)
        target = resolve_step_path(step, "target")
        target.dirname.mkpath
        destination = step_destination(source, target)
        if step.key?("overwrite")
          overwrite = step["overwrite"] == true || step["force"] == true
          raise Errno::EEXIST, destination.to_s if destination.exist? && !overwrite

          FileUtils.rm_rf destination if overwrite && destination != source && (source.exist? || source.symlink?)
          FileUtils.mv source, target
        else
          FileUtils.mv source, target, force: step["force"] == true
        end
        if (marker = temporary_backup_marker(destination))
          marker.dirname.mkpath
          FileUtils.touch marker
        end
        FileUtils.rm_f marker if (marker = temporary_backup_marker(source))
      end
    end
  end
end
