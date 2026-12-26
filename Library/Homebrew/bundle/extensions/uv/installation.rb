# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bundle
    class Uv
      class << self
        sig {
          override.params(
            name:    String,
            with:    T.nilable(T::Array[String]),
            source:  T.nilable(String),
            verbose: T::Boolean,
            upgrade: T::Boolean,
          ).returns(T::Boolean)
        }
        def install_package!(name, with: nil, source: nil, verbose: false, upgrade: false)
          require "formula"
          require "utils/path"

          requirement = if upgrade
            upgrade_requirement(name, source:)
          else
            source.presence || name
          end
          args = ["tool", "install", requirement]
          if upgrade
            args.push("--upgrade", "--python", tool_python(name))
          else
            # Find the newest installed Homebrew Python from opt/bin filenames without loading formulae.
            python = Formula.installed_formula_names
                            .grep(/\Apython(?:@.+)?\z/)
                            .flat_map { |formula_name| Utils::Path.formula_opt_bin(formula_name).glob("python[0-9]*") }
                            .select { |path| path.file? && path.basename.to_s.match?(/\Apython\d+\.\d+\z/) }
                            .max_by { |path| Version.new(path.basename.to_s.delete_prefix("python")) }
            ENV["UV_PYTHON"] = python.to_s if python
          end

          normalize_with(with || []).each do |requirement|
            args << "--with"
            args << requirement
          end

          Bundle.system(package_manager_executable!.to_s, *args, verbose:)
        end

        sig {
          override.params(name: String, with: T.nilable(T::Array[String]), source: T.nilable(String)).returns(T::Boolean)
        }
        def package_outdated?(name, with: nil, source: nil)
          output = SystemCommand.run!(
            package_manager_executable!,
            args:         ["pip", "install", "--dry-run", "--upgrade-package", name,
                           "--python", tool_python(name),
                           upgrade_requirement(name, source:), *normalize_with(with || [])],
            print_stderr: false,
          ).stderr
          return true if output.match?(/^Would (?:install|uninstall) \d+ packages?$/)
          return false if output.lines.any? { |line| line.chomp == "Would make no changes" }

          raise "Invalid uv upgrade plan for #{name}: #{output.inspect}"
        end

        sig { params(name: String, source: T.nilable(String)).returns(String) }
        def upgrade_requirement(name, source:)
          return "#{name} @ #{source}" if source.present?

          packages
          requirement = @requirements&.[](normalize_name(name))
          "#{name}#{requirement}"
        end
        private :upgrade_requirement

        sig { params(name: String).returns(String) }
        def tool_python(name)
          File.join(command_output(package_manager_executable!, args: ["tool", "dir"]).strip,
                    name.split("[", 2).first.to_s.downcase.gsub(/[-_.]+/, "-"), "bin", "python")
        end
        private :tool_python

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
          return false unless install_package!(name, with:, source:, verbose:,
                                                upgrade: package_installed?(name, with:, source:))

          package = normalized_options(name, with: with || [], source:)
          installed_packages << package unless installed_packages.include?(package)
          packages << package unless packages.include?(package)
          true
        end

        sig {
          override.params(
            name:   String,
            with:   T.nilable(T::Array[String]),
            source: T.nilable(String),
          ).returns(T::Boolean)
        }
        def package_installed?(name, with: nil, source: nil)
          installed_packages.include?(package_record(name, with:, source:))
        end

        sig { override.params(name: String, executable: Pathname).returns(T::Boolean) }
        def uninstall_package!(name, executable: Pathname.new(""))
          Bundle.system(executable.to_s, "tool", "uninstall", name, verbose: false)
        end
      end
    end
  end
end
