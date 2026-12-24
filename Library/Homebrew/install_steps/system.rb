# typed: strict
# frozen_string_literal: true

module Homebrew
  module InstallSteps
    class DSL
      sig { void }
      def compile_gsettings_schemas
        add_rebuild_action("compile_gsettings_schemas", "share/glib-2.0/schemas")
      end

      sig { void }
      def gio_querymodules
        ::Utils::Output.odeprecated "`gio_querymodules` in an install steps block", "`update_gio_modules_cache`"
        add_rebuild_action("gio_querymodules", "lib/gio/modules")
      end

      sig { void }
      def update_gio_modules_cache
        add_rebuild_action("gio_querymodules", "lib/gio/modules")
      end

      sig { void }
      def gdk_pixbuf_query_loaders
        ::Utils::Output.odeprecated "`gdk_pixbuf_query_loaders` in an install steps block",
                                    "`update_gdk_pixbuf_loaders_cache`"
        add_step("gdk_pixbuf_query_loaders")
      end

      sig { void }
      def update_gdk_pixbuf_loaders_cache
        add_step("gdk_pixbuf_query_loaders")
      end

      sig { void }
      def gtk_update_icon_cache
        ::Utils::Output.odeprecated "`gtk_update_icon_cache` in an install steps block", "`update_gtk_icon_cache`"
        add_rebuild_action("gtk_update_icon_cache", "share/icons/hicolor")
      end

      sig { void }
      def update_gtk_icon_cache
        add_rebuild_action("gtk_update_icon_cache", "share/icons/hicolor")
      end

      sig { void }
      def update_mime_database
        add_rebuild_action("update_mime_database", "share/mime")
      end

      sig { void }
      def update_desktop_database
        add_rebuild_action("update_desktop_database", "share/applications")
      end

      sig {
        params(
          name:                 ::String,
          matching_certificate: ::T.nilable(::T.any(::String, ::Pathname)),
          base:                 ::T.nilable(::T.any(::String, ::Symbol)),
        ).void
      }
      def delete_keychain_certificate(name, matching_certificate: nil, base: nil)
        ::Utils::Output.odeprecated "`delete_keychain_certificate` in an install steps block",
                                    "`delete_keychain_certificates`"
        add_step("delete_keychain_certificate",
                 "name"                 => name,
                 "matching_certificate" => (path_spec(matching_certificate, base:, default_base: nil) if
                   matching_certificate))
      end

      sig {
        params(
          name:           ::String,
          fingerprint_of: ::T.nilable(::T.any(::String, ::Pathname)),
          base:           ::T.nilable(::T.any(::String, ::Symbol)),
        ).void
      }
      def delete_keychain_certificates(name, fingerprint_of: nil, base: nil)
        add_step("delete_keychain_certificate",
                 "name"                 => name,
                 "matching_certificate" => (path_spec(fingerprint_of, base:, default_base: nil) if fingerprint_of))
      end

      sig {
        params(
          paths:       Paths,
          permissions: ::String,
          base:        ::T.nilable(::T.any(::String, ::Symbol)),
          recursive:   ::T::Boolean,
        ).void
      }
      def set_permissions(paths, permissions, base: nil, recursive: true)
        add_step("set_permissions",
                 "paths"         => path_specs(paths, base:, default_base: @default_base),
                 "permissions"   => permissions,
                 "non_recursive" => !recursive)
      end

      sig {
        params(
          paths:     Paths,
          user:      ::T.nilable(::String),
          group:     ::String,
          base:      ::T.nilable(::T.any(::String, ::Symbol)),
          recursive: ::T::Boolean,
        ).void
      }
      def set_ownership(paths, user: nil, group: "staff", base: nil, recursive: true)
        add_step("set_ownership",
                 "paths"         => path_specs(paths, base:, default_base: @default_base),
                 "user"          => user,
                 "group"         => (group if group != "staff"),
                 "non_recursive" => !recursive)
      end

      sig {
        params(
          source:         ::T.any(::String, ::Pathname),
          id:             ::T.any(::String, ::Pathname),
          base:           ::T.nilable(::T.any(::String, ::Symbol)),
          resolve_source: ::T::Boolean,
        ).void
      }
      def change_dylib_id(source, id, base: nil, resolve_source: false)
        add_step("change_dylib_id",
                 "source"         => path_spec(source, base:, default_base: @default_source_base),
                 "id"             => id.to_s,
                 "resolve_source" => resolve_source)
      end
    end
  end
end
