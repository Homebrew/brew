# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bundle
    class Cargo
      class << self
        sig { override.params(_name: String, _options: Homebrew::Bundle::EntryOptions).returns(T::Boolean) }
        def batch_installable?(_name, _options = {})
          true
        end

        sig { override.params(entries: T::Array[Dsl::Entry], verbose: T::Boolean).returns(T::Boolean) }
        def install_batch!(entries, verbose: false)
          cargo = package_manager_executable!
          success = T.let(true, T::Boolean)
          entries.group_by { |entry| entry.options[:source] }.each do |source, source_entries|
            installed = with_env(cargo_env(cargo)) do
              Bundle.system(cargo.to_s, "install", "--locked", *source_args(T.cast(source, T.nilable(String))),
                            *source_entries.map(&:name), verbose:)
            end
            success &&= installed
          end
          success
        end

        sig {
          override.params(
            name:    String,
            with:    T.nilable(T::Array[String]),
            source:  T.nilable(String),
            verbose: T::Boolean,
          ).returns(T::Boolean)
        }
        def install_package!(name, with: nil, source: nil, verbose: false)
          _ = with

          cargo = package_manager_executable!

          with_env(cargo_env(cargo)) do
            Bundle.system(cargo.to_s, "install", "--locked", *source_args(source), name, verbose:)
          end
        end

        sig { override.params(name: String, executable: Pathname).returns(T::Boolean) }
        def uninstall_package!(name, executable: Pathname.new(""))
          Bundle.system(executable.to_s, "uninstall", name, verbose: false)
        end

        sig { override.params(executable: Pathname).returns(T::Hash[String, String]) }
        def package_manager_env(executable)
          cargo_env(executable)
        end

        sig {
          override.params(
            name:       String,
            with:       T.nilable(T::Array[String]),
            source:     T.nilable(String),
            no_upgrade: T::Boolean,
            verbose:    T::Boolean,
            _options:   Homebrew::Bundle::EntryOption,
          ).returns(T::Boolean)
        }
        def preinstall!(name, with: nil, source: nil, no_upgrade: false, verbose: false, **_options)
          ensure_package_manager_installed!(name, verbose:)

          if package_installed?(name, with:, source:)
            return true if !no_upgrade && package_outdated?(name, with:, source:)

            puts "Skipping install of #{name} #{package_description}. It is already installed." if verbose
            return false
          end

          true
        end

        sig {
          override.params(
            name:       String,
            with:       T.nilable(T::Array[String]),
            source:     T.nilable(String),
            preinstall: T::Boolean,
            no_upgrade: T::Boolean,
            verbose:    T::Boolean,
            force:      T::Boolean,
            _options:   Homebrew::Bundle::EntryOption,
          ).returns(T::Boolean)
        }
        def install!(name, with: nil, source: nil, preinstall: true, no_upgrade: false, verbose: false, force: false,
                     **_options)
          _ = no_upgrade
          _ = force

          return true unless preinstall

          puts "Installing #{name} #{package_description}." if verbose
          return false unless install_package!(name, with:, source:, verbose:)

          package = crate_record(name, source:)
          installed_packages << package unless installed_packages.include?(package)
          packages << package unless packages.include?(package)
          true
        end

        # A branch, tag or revision selected at install time is reported by
        # `cargo install --list` as a URL query, and never more than one of them,
        # but `--git` rejects a query: it has to be passed as the matching flag.
        sig { params(source: T.nilable(String)).returns(T::Array[String]) }
        def source_args(source)
          source = normalize_source(source)
          return [] if source.nil?

          url, _, query = source.partition("?")
          key, _, value = query.partition("=")
          args = ["--git", url]
          args.push("--#{key}", value) if GIT_REFERENCE_KEYS.include?(key)

          args
        end
        private :source_args

        # The resolved revision that `cargo install --list` appends to a git origin
        # is deliberately dropped: a dumped Brewfile has to compare equal to a
        # hand-written one, which a pinned revision would prevent. Anything that is
        # not a git URL has no `source:` to dump, whether it is a registry crate or
        # a local path.
        sig { params(source: T.nilable(String)).returns(T.nilable(String)) }
        def normalize_source(source)
          source = source.presence&.strip&.sub(/#[^#]*\z/, "")
          return if source.blank?
          return source if source.match?(GIT_SOURCE_REGEX)

          nil
        end
        private :normalize_source

        sig { params(cargo: Pathname).returns(T::Hash[String, String]) }
        def cargo_env(cargo)
          {
            "CARGO_HOME"         => ENV.fetch("HOMEBREW_CARGO_HOME", nil),
            "CARGO_INSTALL_ROOT" => ENV.fetch("HOMEBREW_CARGO_INSTALL_ROOT", nil),
            "PATH"               => "#{cargo.dirname}:#{ENV.fetch("PATH")}",
            "RUSTUP_HOME"        => ENV.fetch("HOMEBREW_RUSTUP_HOME", nil),
          }.compact
        end
        private :cargo_env
      end
    end
  end
end
