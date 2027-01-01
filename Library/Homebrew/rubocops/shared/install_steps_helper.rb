# typed: strict
# frozen_string_literal: true

require "rubocops/shared/helper_functions"
require "rubocops/shared/install_steps_compatibility"
require "rubocops/shared/install_steps_helper/conversion"
require "rubocops/shared/install_steps_helper/files"
require "rubocops/shared/install_steps_helper/paths"
require "rubocops/shared/install_steps_helper/permissions"
require "rubocops/shared/install_steps_helper/source"
require "rubocops/shared/install_steps_helper/validation"

module RuboCop
  module Cop
    # @requires_ancestor: RuboCop::Cop::Base
    module InstallStepsHelper
      include HelperFunctions
      include InstallStepsCompatibility

      OFFICIAL_HOMEBREW_TAP_PATH_REGEX = %r{(?:\A|/)Taps/homebrew/homebrew-[\w-]+/}i
      FILE_PREPARATION_STEP_METHODS =
        [:mkdir, :mkdir_p, :touch, :move, :mv, :move_children, :move_contents, :copy, :remove, :inreplace,
         :symlink,
         :ln_s, :ln_sf].freeze
      LINK_STEP_METHODS = [:link_dir, :link_children, :symlink_tree, :symlink_children].freeze
      CONFIG_WRITE_STEP_METHODS = [:write, :write_file].freeze
      SERVICE_DATA_STEP_METHODS = [:init_data_dir].freeze
      REBUILD_ACTION_STEP_METHODS =
        [:compile_gsettings_schemas, :gio_querymodules, :update_gio_modules_cache, :gdk_pixbuf_query_loaders,
         :update_gdk_pixbuf_loaders_cache, :gtk_update_icon_cache, :update_gtk_icon_cache,
         :update_mime_database, :update_desktop_database].freeze
      KEYCHAIN_STEP_METHODS = [:delete_keychain_certificate, :delete_keychain_certificates].freeze
      PERMISSION_STEP_METHODS = [:set_permissions, :set_ownership].freeze
      COMMAND_STEP_METHODS = [:run, :terminate_process].freeze
      MACHO_STEP_METHODS = [:change_dylib_id].freeze
      NOTICE_STEP_METHODS = [:warn].freeze
      FORMULA_ACTION_STEP_METHODS =
        [:configure_gcc_runtime, :install_gzipped_executable, :configure_glibc_runtime,
         :configure_clang_system, :configure_php, :bootstrap_cpython, :bootstrap_pypy].freeze
      STEP_SCOPE_METHODS = [:if_path_exists, :unless_path_exists, :on_macos, :on_linux].freeze
      COMPATIBILITY_STEP_METHOD_REPLACEMENTS = T.let(
        {
          mkdir:                       :mkdir_p,
          mv:                          :move,
          move_children:               :move_contents,
          ln_s:                        :symlink,
          ln_sf:                       :symlink,
          link_dir:                    :symlink_tree,
          link_children:               :symlink_children,
          write:                       :write_file,
          gio_querymodules:            :update_gio_modules_cache,
          gdk_pixbuf_query_loaders:    :update_gdk_pixbuf_loaders_cache,
          gtk_update_icon_cache:       :update_gtk_icon_cache,
          delete_keychain_certificate: :delete_keychain_certificates,
        }.freeze,
        T::Hash[Symbol, Symbol],
      )
      COMPATIBILITY_STEP_METHODS = T.let(COMPATIBILITY_STEP_METHOD_REPLACEMENTS.keys.freeze, T::Array[Symbol])
      COMPATIBILITY_STEP_KEYWORD_REPLACEMENTS = T.let(
        {
          move:                         { force: :overwrite }.freeze,
          mv:                           { force: :overwrite }.freeze,
          symlink:                      { force: :overwrite, uninstall: :remove_on_uninstall }.freeze,
          ln_s:                         { force: :overwrite, uninstall: :remove_on_uninstall }.freeze,
          ln_sf:                        { uninstall: :remove_on_uninstall }.freeze,
          delete_keychain_certificate:  { matching_certificate: :fingerprint_of }.freeze,
          delete_keychain_certificates: { matching_certificate: :fingerprint_of }.freeze,
        }.freeze,
        T::Hash[Symbol, T::Hash[Symbol, Symbol]],
      )
      ALLOWED_STEP_METHODS = T.let(
        [*FILE_PREPARATION_STEP_METHODS, *LINK_STEP_METHODS, *CONFIG_WRITE_STEP_METHODS, *SERVICE_DATA_STEP_METHODS,
         *REBUILD_ACTION_STEP_METHODS, :set_permissions, *COMMAND_STEP_METHODS, *NOTICE_STEP_METHODS,
         *MACHO_STEP_METHODS, *FORMULA_ACTION_STEP_METHODS, *STEP_SCOPE_METHODS].freeze,
        T::Array[Symbol],
      )
      CASK_ALLOWED_STEP_METHODS = T.let(
        [*FILE_PREPARATION_STEP_METHODS, *CONFIG_WRITE_STEP_METHODS, *KEYCHAIN_STEP_METHODS,
         *PERMISSION_STEP_METHODS, *COMMAND_STEP_METHODS, *MACHO_STEP_METHODS, *STEP_SCOPE_METHODS].freeze,
        T::Array[Symbol],
      )

      # `dstr` covers heredocs such as `write` content; interpolation is limited
      # to known template values below.
      ALLOWED_STEP_ARGUMENT_NODE_TYPES = [:array, :dstr, :hash, :int, :nil, :pair, :regexp, :regopt, :str,
                                          :sym].freeze

      canonical_methods = (ALLOWED_STEP_METHODS - COMPATIBILITY_STEP_METHODS).map do |method|
        "`#{method}`"
      end.join(", ")
      resolved_step_block_msg = "Steps blocks may only contain install step DSL calls. Prefer canonical calls: " \
                                "#{canonical_methods}."
      STEP_BLOCK_MSG = T.let(resolved_step_block_msg.freeze, String)
      BREW_RUBY_STEP_MSG = "Install steps must not use `brew ruby` because it enables developer mode."
      LEGACY_STEP_METHOD_MSG = "Use `%<replacement>s` instead of legacy install step `%<method>s`."
      LEGACY_STEP_KEYWORD_MSG = "Use `%<replacement>s:` instead of legacy install step keyword `%<keyword>s:`."
      SIMPLE_STEP_CONVERSION_MSG = "Use `%<steps_block>s` for simple file preparation."
      rebuild_action_step_lines = T.let([
        [
          "system Formula[\"glib\"].opt_bin/\"glib-compile-schemas\", " \
          "HOMEBREW_PREFIX/\"share/glib-2.0/schemas\"",
          "compile_gsettings_schemas",
        ],
        [
          "system Formula[\"gdk-pixbuf\"].opt_bin/\"gdk-pixbuf-query-loaders\", " \
          "\"--update-cache\"",
          "update_gdk_pixbuf_loaders_cache",
        ],
        [
          "system Formula[\"gtk+3\"].opt_bin/\"gtk3-update-icon-cache\", " \
          "\"-q\", \"-t\", \"-f\", HOMEBREW_PREFIX/\"share/icons/hicolor\"",
          "update_gtk_icon_cache",
        ],
        [
          "system Formula[\"shared-mime-info\"].opt_bin/\"update-mime-database\", " \
          "HOMEBREW_PREFIX/\"share/mime\"",
          "update_mime_database",
        ],
        [
          "system Formula[\"desktop-file-utils\"].opt_bin/\"update-desktop-database\", " \
          "HOMEBREW_PREFIX/\"share/applications\"",
          "update_desktop_database",
        ],
      ], T::Array[[String, String]]).to_h
      REBUILD_ACTION_STEP_LINES = T.let(rebuild_action_step_lines.freeze, T::Hash[String, String])

      sig { params(file_path: String).returns(T::Boolean) }
      def official_homebrew_tap?(file_path)
        file_path.match?(OFFICIAL_HOMEBREW_TAP_PATH_REGEX)
      end

      sig { params(allowed_methods: T::Array[Symbol]).returns(String) }
      def step_block_msg(allowed_methods)
        canonical_methods = (allowed_methods - COMPATIBILITY_STEP_METHODS).map { |method| "`#{method}`" }.join(", ")
        "Steps blocks may only contain install step DSL calls. Prefer canonical calls: #{canonical_methods}."
      end

      sig {
        params(
          block_node:      RuboCop::AST::BlockNode,
          allowed_methods: T::Array[Symbol],
        ).void
      }
      def add_compatibility_step_offenses(block_node, allowed_methods: ALLOWED_STEP_METHODS)
        block_node.each_descendant(:send) do |node|
          send_node = T.cast(node, RuboCop::AST::SendNode)
          method = send_node.method_name
          next if send_node.receiver || !allowed_methods.include?(method)

          if (replacement = COMPATIBILITY_STEP_METHOD_REPLACEMENTS[method])
            selector = send_node.loc.selector || send_node
            add_offense(selector,
                        message: Kernel.format(LEGACY_STEP_METHOD_MSG, method:, replacement:)) do |corrector|
              corrector.replace(selector, replacement.to_s)
              add_compatibility_step_method_corrections(corrector, send_node)
            end
          end
          add_compatibility_step_keyword_offenses(send_node)
        end
      end

      class InstallStepPath < T::Struct
        const :path, String
        const :base, T.nilable(Symbol)
        const :source, T.nilable(String), default: nil
      end
    end
  end
end
