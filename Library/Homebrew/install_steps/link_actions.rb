# typed: strict
# frozen_string_literal: true

module Homebrew
  module InstallSteps
    class DSL
      sig {
        params(
          source:              ::T.any(::String, ::Pathname),
          target:              ::T.any(::String, ::Pathname),
          source_base:         ::T.nilable(::T.any(::String, ::Symbol)),
          target_base:         ::T.nilable(::T.any(::String, ::Symbol)),
          source_formula:      ::T.nilable(::String),
          target_formula:      ::T.nilable(::String),
          force:               ::T::Boolean,
          uninstall:           ::T::Boolean,
          overwrite:           ::T::Boolean,
          remove_on_uninstall: ::T::Boolean,
          source_glob:         ::T::Boolean,
          sudo:                ::T.any(::T::Boolean, ::Symbol),
        ).void
      }
      def symlink(source, target, source_base: nil, target_base: nil, source_formula: nil, target_formula: nil,
                  force: false, uninstall: false, overwrite: false, remove_on_uninstall: false,
                  source_glob: false, sudo: false)
        ::Utils::Output.odeprecated "`force:` in `symlink`", "`overwrite:` in `symlink`" if force
        if uninstall
          ::Utils::Output.odeprecated "`uninstall:` in `symlink`", "`remove_on_uninstall:` in `symlink`"
        end

        add_step("symlink",
                 "source"      => path_spec(source, base: source_base, formula: source_formula,
                                    default_base: @default_source_base),
                 "target"      => path_spec(target, base: target_base, formula: target_formula,
                                    default_base: @default_target_base),
                 "force"       => (true if force || overwrite),
                 "uninstall"   => (true if uninstall || remove_on_uninstall),
                 "source_glob" => source_glob,
                 "sudo"        => sudo.is_a?(::Symbol) ? sudo.to_s : sudo)
      end

      sig {
        params(
          source:         ::T.any(::String, ::Pathname),
          target:         ::T.any(::String, ::Pathname),
          source_base:    ::T.nilable(::T.any(::String, ::Symbol)),
          target_base:    ::T.nilable(::T.any(::String, ::Symbol)),
          source_formula: ::T.nilable(::String),
          target_formula: ::T.nilable(::String),
          force:          ::T::Boolean,
          uninstall:      ::T::Boolean,
        ).void
      }
      def ln_s(source, target, source_base: nil, target_base: nil, source_formula: nil, target_formula: nil,
               force: false, uninstall: false)
        ::Utils::Output.odeprecated "`ln_s` in an install steps block", "`symlink`"
        symlink(source, target, source_base:, target_base:, source_formula:, target_formula:,
                overwrite: force, remove_on_uninstall: uninstall)
      end

      sig {
        params(
          source:         ::T.any(::String, ::Pathname),
          target:         ::T.any(::String, ::Pathname),
          source_base:    ::T.nilable(::T.any(::String, ::Symbol)),
          target_base:    ::T.nilable(::T.any(::String, ::Symbol)),
          source_formula: ::T.nilable(::String),
          target_formula: ::T.nilable(::String),
          uninstall:      ::T::Boolean,
        ).void
      }
      def ln_sf(source, target, source_base: nil, target_base: nil, source_formula: nil, target_formula: nil,
                uninstall: false)
        ::Utils::Output.odeprecated "`ln_sf` in an install steps block", "`symlink`"
        symlink(source, target, source_base:, target_base:, source_formula:, target_formula:,
                overwrite: true, remove_on_uninstall: uninstall)
      end

      sig {
        params(
          source:      ::T.any(::String, ::Pathname),
          target:      ::T.any(::String, ::Pathname),
          source_base: ::T.nilable(::T.any(::String, ::Symbol)),
          target_base: ::T.nilable(::T.any(::String, ::Symbol)),
        ).void
      }
      def link_dir(source, target, source_base: nil, target_base: :homebrew_prefix)
        ::Utils::Output.odeprecated "`link_dir` in an install steps block", "`symlink_tree`"
        add_step("link_dir",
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
      def symlink_tree(source, target, source_base: nil, target_base: :homebrew_prefix)
        add_step("link_dir",
                 "source" => path_spec(source, base: source_base, default_base: @default_source_base),
                 "target" => path_spec(target, base: target_base, default_base: @default_target_base))
      end

      sig {
        params(
          source:      ::T.any(::String, ::Pathname),
          target:      ::T.nilable(::T.any(::String, ::Pathname)),
          source_base: ::T.nilable(::T.any(::String, ::Symbol)),
          target_base: ::T.nilable(::T.any(::String, ::Symbol)),
          prefix:      ::String,
          suffix:      ::String,
        ).void
      }
      def link_children(source, target = nil, source_base: nil, target_base: :homebrew_prefix, prefix: "", suffix: "")
        ::Utils::Output.odeprecated "`link_children` in an install steps block", "`symlink_children`"
        add_step("link_children",
                 "source" => path_spec(source, base: source_base, default_base: @default_source_base),
                 "target" => path_spec(target || source, base: target_base, default_base: @default_target_base),
                 "prefix" => prefix,
                 "suffix" => suffix)
      end

      sig {
        params(
          source:      ::T.any(::String, ::Pathname),
          target:      ::T.nilable(::T.any(::String, ::Pathname)),
          source_base: ::T.nilable(::T.any(::String, ::Symbol)),
          target_base: ::T.nilable(::T.any(::String, ::Symbol)),
          prefix:      ::String,
          suffix:      ::String,
        ).void
      }
      def symlink_children(source, target = nil, source_base: nil, target_base: :homebrew_prefix, prefix: "",
                           suffix: "")
        add_step("link_children",
                 "source" => path_spec(source, base: source_base, default_base: @default_source_base),
                 "target" => path_spec(target || source, base: target_base, default_base: @default_target_base),
                 "prefix" => prefix,
                 "suffix" => suffix)
      end
    end
  end
end
