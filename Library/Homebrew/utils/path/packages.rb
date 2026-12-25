# typed: strict
# frozen_string_literal: true

module Utils
  module Path
    # The installed prefix directories for one or more formula names.
    #
    # @api public
    sig { params(formula_names: T.any(String, T::Array[String])).returns(T::Array[Pathname]) }
    def self.formula_installed_prefixes(formula_names)
      Array(formula_names).map { |formula_name| HOMEBREW_CELLAR/Utils.name_from_full_name(formula_name) }
                          .select(&:directory?)
                          .uniq(&:realpath)
                          .flat_map(&:subdirs)
                          .sort_by { |prefix| prefix.basename.to_s }
    end

    # The current `PATH` with a formula's stable `bin` directory prepended.
    #
    # @api public
    sig { params(formula_name: String, paths: PATH::Elements).returns(PATH) }
    def self.formula_opt_bin_path(formula_name, *paths)
      PATH.new(formula_opt_bin(formula_name), *paths, ENV.fetch("PATH"))
    end

    # An environment hash with `PATH` prepended by a formula's stable `bin` directory.
    #
    # @api public
    sig { params(formula_name: String, paths: PATH::Elements).returns(T::Hash[String, String]) }
    def self.formula_opt_bin_env(formula_name, *paths)
      { "PATH" => formula_opt_bin_path(formula_name, *paths).to_s }
    end

    T::Sig::WithoutRuntime.sig { params(_path: Pathname, _package_type: Symbol).returns(T::Boolean) }
    def self.loadable_package_path?(_path, _package_type)
      odeprecated "Utils::Path.loadable_package_path?", "explicit internal Formulary/CaskLoader.from_path calls"
      false
    end

    # Accept bare package names or user/tap/name references, never filesystem paths.
    T::Sig::WithoutRuntime.sig { params(name: T.anything).returns(T::Boolean) }
    def self.valid_package_name?(name)
      case name
      when String
        name.match?(HOMEBREW_PACKAGE_REFERENCE_REGEX) &&
          !name.split("/").intersect?(Utils::INVALID_PATH_COMPONENTS)
      else
        false
      end
    end

    # Resolve an audited source path to its registered tap file, including symlinked checkouts.
    # @api private
    sig { params(path: Pathname, package_type: Symbol).returns(T.nilable(Pathname)) }
    def self.tap_package_path(path, package_type)
      return unless path.file?

      require "api/env"

      path = path.expand_path
      tap = Tap.from_path(path)
      unless tap
        path = path.realpath
        tap = Tap.installed.find do |installed_tap|
          installed_tap.path.directory? && path.to_s.start_with?("#{installed_tap.path.realpath}/")
        end
        return unless tap
      end

      files = Homebrew::API.with_no_api_env do
        if package_type == :formula
          tap.formula_files
        else
          tap.cask_files
        end
      end
      # Tap caches file lists sorted by full path.
      return path if files.bsearch { |file| file.to_s >= path.to_s } == path

      candidate = tap.path/path.realpath.relative_path_from(tap.path.realpath)
      candidate if files.bsearch { |file| file.to_s >= candidate.to_s } == candidate
    end
  end
end
