# typed: strict
# frozen_string_literal: true

module Homebrew
  module InstallSteps
    class Runner
      private

      sig { params(source: SystemCommandArg, target: Pathname, step: Step).void }
      def create_symlink(source, target, step)
        target.dirname.mkpath
        if step["sudo"] == true || (step["sudo"] == "if_needed" && !target.dirname.writable?)
          args = ["-s"]
          args << "-f" if step["force"] == true
          @command.run!("/bin/ln", args: [*args, source, target], sudo: true)
        else
          FileUtils.rm_f target if step["force"] == true
          File.symlink source, target
        end
      end

      sig { params(path: Pathname, step: Step).returns(Pathname) }
      def read_symlink(path, step)
        path.readlink
      rescue Errno::EACCES
        raise if step["sudo"] != true && step["sudo"] != "if_needed"

        Pathname(@command.run!("/usr/bin/readlink", args: ["-n", path], sudo: true).stdout)
      end

      sig { params(step: Step).void }
      def run_init_data_dir(step)
        using = step_string(step, "using")
        marker = case using
        when "postgresql_initdb"
          "PG_VERSION"
        when "mysql_initialize"
          "mysql/general_log.CSM"
        when "mariadb_install_db"
          "mysql/user.frm"
        else
          raise ArgumentError, "unknown data directory initialiser: #{using}"
        end

        path = resolve_step_path(step, "path")
        path.mkpath
        return if ENV["HOMEBREW_GITHUB_ACTIONS"].present?
        return if (path/marker).exist?

        bin = context_path("bin")
        prefix = context_path("prefix")
        case using
        when "postgresql_initdb"
          locale = step["locale"] || "en_US.UTF-8"
          run_command bin/"initdb", "--locale=#{locale}", "-E", "UTF-8", path
        when "mysql_initialize"
          with_env(TMPDIR: nil) do
            run_command bin/"mysqld", "--initialize-insecure", "--user=#{ENV.fetch("USER")}",
                        "--basedir=#{prefix}", "--datadir=#{path}", "--tmpdir=/tmp"
          end
        when "mariadb_install_db"
          with_env(TMPDIR: nil) do
            run_command bin/"mysql_install_db", "--verbose", "--user=#{ENV.fetch("USER")}",
                        "--basedir=#{prefix}", "--datadir=#{path}", "--tmpdir=/tmp"
          end
        end
      end

      sig { params(step: Step).void }
      def run_link_step(step)
        case step.fetch("type")
        when "link_dir"
          source_dir = resolve_step_path(step, "source")
          target_dir = resolve_step_path(step, "target")
          link_directory_contents(source_dir, target_dir)
        when "link_children"
          target_dir = resolve_step_path(step, "target")
          target_dir.mkpath
          link_prefix = expand_template_tokens(step["prefix"].to_s)
          link_suffix = expand_template_tokens(step["suffix"].to_s)
          resolve_step_path(step, "source").each_child do |source|
            target_dir.install_symlink source => "#{link_prefix}#{source.basename}#{link_suffix}"
          end
        when "symlink"
          target = resolve_step_path(step, "target")
          if step["source_glob"] == true
            sources = expand_path_glob(step_path(step, "source"))
            return if sources.empty?

            if sources.length > 1 || target.directory?
              target.mkpath
              sources.each { |source| create_symlink(source, target/source.basename, step) }
            else
              create_symlink(sources.fetch(0), target, step)
            end
          else
            create_symlink(link_source(step_path(step, "source")), target, step)
          end
        end
      end

      sig { params(source_dir: Pathname, target_dir: Pathname).void }
      def link_directory_contents(source_dir, target_dir)
        source_dir.find do |source|
          link_target = target_dir/source.relative_path_from(source_dir)
          next if source.basename.to_s == ".DS_Store"
          next if link_target.directory? && !link_target.symlink?

          FileUtils.rm_f(link_target) if link_target.exist? || link_target.symlink?
          if source.symlink? || source.file?
            link_target.parent.install_symlink source
          elsif source.directory?
            link_target.mkpath
          end
        end
      end
    end
  end
end
