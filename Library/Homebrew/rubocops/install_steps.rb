# typed: strict
# frozen_string_literal: true

require "rubocops/extend/formula_cop"
require "rubocops/shared/install_steps_helper"

module RuboCop
  module Cop
    module FormulaAudit
      # Checks declarative install step usage.
      class InstallSteps < FormulaCop
        extend AutoCorrector
        include InstallStepsHelper

        CONFLICT_MSG = "`post_install` and `post_install_steps` cannot both be used."
        LEGACY_POST_INSTALL_MSG = "Formulae must use `post_install_steps` instead of `post_install`."
        REDUNDANT_SERVICE_PATH_DIRS_MSG = "`%<block>s` only creates directories created by `brew services`."
        EXPLICIT_BASE_MSG = "Formula install-step paths must specify their base explicitly."
        EXPLICIT_BASE_STEP_METHODS = [:if_path_exists, :unless_path_exists, :mkdir, :mkdir_p, :touch, :remove,
                                      :inreplace, :write, :write_file, :init_data_dir, :set_permissions].freeze
        RUN_PATH_KEYWORDS = [:stdin_path, :stdout_path, :chdir].freeze
        ABSOLUTE_PATH_TEMPLATE_TOKENS = %w[
          HOMEBREW_PREFIX HOMEBREW_CELLAR prefix opt_prefix bin sbin lib libexec share pkgshare var etc pkgetc rack
          staged_path appdir caskroom_path temp bash_completion zsh_completion fish_completion pwsh_completion
        ].freeze
        CERTIFICATE_REMOVE_SOURCE = 'rm(pkgetc/"cert.pem") if (pkgetc/"cert.pem").exist?'
        CERTIFICATE_INSTALL_SYMLINK_SOURCE =
          'pkgetc.install_symlink Formula["ca-certificates"].pkgetc/"cert.pem"'
        GITHUB_ACTIONS_GUARD_SOURCE = "return if ENV[\"HOMEBREW_GITHUB_ACTIONS\"]"
        MYSQL_FORMULA_CLASS_REGEX = /\AMysql(?:AT\d+)?\z/
        MYSQL_DATADIR_METHOD_SOURCE = "def datadir var/\"mysql\" end"
        mysql_initialise_source = <<~'RUBY'.gsub(/\s+/, " ").strip
          unless (datadir/"mysql/general_log.CSM").exist?
            ENV["TMPDIR"] = nil
            system bin/"mysqld", "--initialize-insecure", "--user=#{ENV["USER"]}",
                                 "--basedir=#{prefix}", "--datadir=#{datadir}", "--tmpdir=/tmp"
          end
        RUBY
        MYSQL_INITIALISE_SOURCE = T.let(mysql_initialise_source.freeze, String)
        mariadb_initialise_source = <<~'RUBY'.gsub(/\s+/, " ").strip
          unless File.exist? "#{var}/mysql/mysql/user.frm"
            ENV["TMPDIR"] = nil
            system bin/"mysql_install_db", "--verbose", "--user=#{ENV["USER"]}",
              "--basedir=#{prefix}", "--datadir=#{var}/mysql", "--tmpdir=/tmp"
          end
        RUBY
        MARIADB_INITIALISE_SOURCE = T.let(mariadb_initialise_source.freeze, String)
        POSTGRESQL_DATADIR_METHOD_SOURCE = "def postgresql_datadir var/name end"
        POSTGRESQL_MARKER_METHOD_SOURCE = "def pg_version_exists? (postgresql_datadir/\"PG_VERSION\").exist? end"
        POSTGRESQL_INIT_SOURCE_REGEX = Regexp.new(
          '\Asystem bin/"initdb", "--locale=(C|en_US\\.UTF-8)", "-E", "UTF-8", ' \
          'postgresql_datadir unless pg_version_exists\\?\\z',
        ).freeze
        postgresql_link_dir_source = <<~RUBY.gsub(/\s+/, " ").strip
          %w[include lib share].each do |dir|
            dst_dir = HOMEBREW_PREFIX/dir/name
            src_dir = prefix/dir/"postgresql"
            src_dir.find do |src|
              dst = dst_dir/src.relative_path_from(src_dir)
              next if dst.directory? && !dst.symlink? && src.directory? && !src.symlink?

              rm_r(dst) if dst.exist? || dst.symlink?
              if src.symlink? || src.file?
                Find.prune if src.basename.to_s == ".DS_Store"
                dst.parent.install_symlink src
              elsif src.directory?
                dst.mkpath
              end
            end
          end
        RUBY
        POSTGRESQL_LINK_DIR_SOURCE = T.let(postgresql_link_dir_source.freeze, String)
        POSTGRESQL_LINK_CHILDREN_SOURCE =
          "bin.each_child { |f| (HOMEBREW_PREFIX/\"bin\").install_symlink " \
          "f => \"\#{f.basename}-\#{version.major}\" }"

        sig { override.params(formula_nodes: FormulaNodes).void }
        def audit_formula(formula_nodes)
          return if (body_node = formula_nodes.body_node).nil?

          service_path_dirs = service_path_dirs(find_block(body_node, :service))
          post_install_steps_block = find_block(body_node, :post_install_steps)
          post_install_method = find_method_def(body_node, :post_install)

          if post_install_steps_block && post_install_method
            offending_node(post_install_steps_block)
            problem CONFLICT_MSG
          end

          redundant_post_install_steps = post_install_steps_block.present? &&
                                         redundant_service_path_dirs_block?(post_install_steps_block,
                                                                            service_path_dirs,
                                                                            :post_install_steps)
          audit_step_block(post_install_steps_block) unless redundant_post_install_steps
          add_redundant_service_path_dirs_offense(post_install_steps_block, service_path_dirs, :post_install_steps)
          redundant_post_install = post_install_method.present? &&
                                   redundant_service_path_dirs_block?(post_install_method, service_path_dirs,
                                                                      :post_install)
          add_redundant_service_path_dirs_offense(post_install_method, service_path_dirs, :post_install)
          return if redundant_post_install

          converted_post_install = autocorrect_post_install_method?(post_install_method, post_install_steps_block,
                                                                    body_node, formula_nodes.class_node.const_name)
          return if post_install_method.nil? || converted_post_install

          add_offense(post_install_method, message: LEGACY_POST_INSTALL_MSG)
        end
      end

      require_relative "install_steps/paths"
      require_relative "install_steps/post_install"
      require_relative "install_steps/databases"
      require_relative "install_steps/service_paths"
    end
  end
end
