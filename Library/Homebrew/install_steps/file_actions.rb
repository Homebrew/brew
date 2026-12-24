# typed: strict
# frozen_string_literal: true

module Homebrew
  module InstallSteps
    class DSL
      sig { params(path: ::T.any(::String, ::Pathname), base: ::T.nilable(::T.any(::String, ::Symbol))).void }
      def mkdir(path, base: nil)
        ::Utils::Output.odeprecated "`mkdir` in an install steps block", "`mkdir_p`"
        add_step("mkdir", "path" => path_spec(path, base:, default_base: @default_base))
      end

      sig { params(path: ::T.any(::String, ::Pathname), base: ::T.nilable(::T.any(::String, ::Symbol))).void }
      def mkdir_p(path, base: nil)
        add_step("mkdir_p", "path" => path_spec(path, base:, default_base: @default_base))
      end

      sig { params(path: ::T.any(::String, ::Pathname), base: ::T.nilable(::T.any(::String, ::Symbol))).void }
      def touch(path, base: nil)
        add_step("touch", "path" => path_spec(path, base:, default_base: @default_base))
      end

      sig {
        params(
          source:      ::T.any(::String, ::Pathname),
          target:      ::T.any(::String, ::Pathname),
          source_base: ::T.nilable(::T.any(::String, ::Symbol)),
          target_base: ::T.nilable(::T.any(::String, ::Symbol)),
          force:       ::T::Boolean,
          overwrite:   ::T::Boolean,
          source_glob: ::T::Boolean,
        ).void
      }
      def move(source, target, source_base: nil, target_base: nil, force: false, overwrite: true, source_glob: false)
        ::Utils::Output.odeprecated "`force:` in `move`", "`overwrite:` in `move`" if force

        add_step("move",
                 "source"      => path_spec(source, base: source_base, default_base: @default_source_base),
                 "target"      => path_spec(target, base: target_base, default_base: @default_target_base),
                 "force"       => force,
                 "overwrite"   => overwrite,
                 "source_glob" => source_glob)
      end

      sig {
        params(
          source:      ::T.any(::String, ::Pathname),
          target:      ::T.any(::String, ::Pathname),
          source_base: ::T.nilable(::T.any(::String, ::Symbol)),
          target_base: ::T.nilable(::T.any(::String, ::Symbol)),
          force:       ::T::Boolean,
          overwrite:   ::T::Boolean,
          source_glob: ::T::Boolean,
        ).void
      }
      def mv(source, target, source_base: nil, target_base: nil, force: false, overwrite: true, source_glob: false)
        ::Utils::Output.odeprecated "`mv` in an install steps block", "`move`"
        move(source, target, source_base:, target_base:, overwrite: overwrite || force, source_glob:)
      end

      sig {
        params(
          source:      ::T.any(::String, ::Pathname),
          target:      ::T.any(::String, ::Pathname),
          source_base: ::T.nilable(::T.any(::String, ::Symbol)),
          target_base: ::T.nilable(::T.any(::String, ::Symbol)),
        ).void
      }
      def move_children(source, target, source_base: nil, target_base: nil)
        ::Utils::Output.odeprecated "`move_children` in an install steps block", "`move_contents`"
        add_step("move_children",
                 "source" => path_spec(source, base: source_base, default_base: @default_source_base),
                 "target" => path_spec(target, base: target_base, default_base: @default_target_base))
      end

      sig {
        params(
          source:      ::T.any(::String, ::Pathname),
          target:      ::T.any(::String, ::Pathname),
          source_base: ::T.nilable(::T.any(::String, ::Symbol)),
          target_base: ::T.nilable(::T.any(::String, ::Symbol)),
        ).void
      }
      def move_contents(source, target, source_base: nil, target_base: nil)
        add_step("move_contents",
                 "source" => path_spec(source, base: source_base, default_base: @default_source_base),
                 "target" => path_spec(target, base: target_base, default_base: @default_target_base))
      end

      sig {
        params(
          source:      ::T.any(::String, ::Pathname),
          target:      ::T.any(::String, ::Pathname),
          source_base: ::T.nilable(::T.any(::String, ::Symbol)),
          target_base: ::T.nilable(::T.any(::String, ::Symbol)),
          recursive:   ::T::Boolean,
          overwrite:   ::T::Boolean,
          source_glob: ::T::Boolean,
        ).void
      }
      def copy(source, target, source_base: nil, target_base: nil, recursive: false, overwrite: true,
               source_glob: false)
        add_step("copy",
                 "source"      => path_spec(source, base: source_base, default_base: @default_source_base),
                 "target"      => path_spec(target, base: target_base, default_base: @default_target_base),
                 "recursive"   => recursive,
                 "overwrite"   => (false unless overwrite),
                 "source_glob" => source_glob)
      end

      sig {
        params(
          paths:                   Paths,
          base:                    ::T.nilable(::T.any(::String, ::Symbol)),
          recursive:               ::T::Boolean,
          sudo:                    ::T.any(::T::Boolean, ::Symbol),
          symlink_target_contains: ::T.nilable(::String),
          content_contains:        ::T.nilable(::String),
        ).void
      }
      def remove(paths, base: nil, recursive: false, sudo: false, symlink_target_contains: nil,
                 content_contains: nil)
        add_step("remove",
                 "paths"                   => path_specs(paths, base:, default_base: @default_base),
                 "recursive"               => recursive,
                 "sudo"                    => sudo.is_a?(::Symbol) ? sudo.to_s : sudo,
                 "symlink_target_contains" => symlink_target_contains,
                 "content_contains"        => content_contains)
      end

      sig {
        params(
          path:         ::T.any(::String, ::Pathname),
          before:       ::T.any(::String, ::Regexp),
          after:        ::String,
          base:         ::T.nilable(::T.any(::String, ::Symbol)),
          audit_result: ::T::Boolean,
          global:       ::T::Boolean,
        ).void
      }
      def inreplace(path, before, after, base: nil, audit_result: true, global: true)
        add_step("inreplace",
                 "path"           => path_spec(path, base:, default_base: @default_base),
                 "before"         => before.is_a?(::Regexp) ? before.source : before,
                 "after"          => after,
                 "regexp"         => before.is_a?(::Regexp),
                 "regexp_options" => (before.options if before.is_a?(::Regexp)),
                 "skip_audit"     => !audit_result,
                 "first_only"     => !global)
      end

      sig {
        params(
          path:      ::T.any(::String, ::Pathname),
          content:   ::String,
          base:      ::T.nilable(::T.any(::String, ::Symbol)),
          overwrite: ::T::Boolean,
        ).void
      }
      def write(path, content, base: nil, overwrite: false)
        ::Utils::Output.odeprecated "`write` in an install steps block", "`write_file`"
        content = "#{content}\n" unless content.end_with?("\n")
        add_step("write",
                 "path"      => path_spec(path, base:, default_base: @default_base),
                 "content"   => content,
                 "overwrite" => (true if overwrite))
      end

      sig {
        params(
          path:           ::T.any(::String, ::Pathname),
          content:        ::String,
          base:           ::T.nilable(::T.any(::String, ::Symbol)),
          overwrite:      ::T::Boolean,
          append_newline: ::T::Boolean,
        ).void
      }
      def write_file(path, content, base: nil, overwrite: true, append_newline: false)
        content = "#{content}\n" if append_newline && !content.end_with?("\n")
        add_step("write",
                 "path"      => path_spec(path, base:, default_base: @default_base),
                 "content"   => content,
                 "overwrite" => (true if overwrite))
      end

      sig {
        params(
          path:   ::T.any(::String, ::Pathname),
          using:  ::T.any(::String, ::Symbol),
          base:   ::T.nilable(::T.any(::String, ::Symbol)),
          locale: ::T.nilable(::String),
        ).void
      }
      def init_data_dir(path, using:, base: nil, locale: nil)
        using = case using.to_s
        when "postgresql" then "postgresql_initdb"
        when "mysql" then "mysql_initialize"
        when "mariadb" then "mariadb_install_db"
        else using.to_s
        end
        add_step("init_data_dir",
                 "path"   => path_spec(path, base:, default_base: @default_base),
                 "using"  => using,
                 "locale" => locale)
      end
    end
  end
end
