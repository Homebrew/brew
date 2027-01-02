# typed: strict
# frozen_string_literal: true

module Homebrew
  module Style
    RUBOCOP = T.let((HOMEBREW_LIBRARY_PATH/"utils/rubocop.rb").freeze, Pathname)

    sig {
      params(
        files:       T::Array[Pathname],
        output_type: Symbol,
        fix:         T::Boolean,
        todo:        T::Boolean,
        except_cops: T.nilable(T::Array[String]),
        only_cops:   T.nilable(T::Array[String]),
        reset_cache: T::Boolean,
        debug:       T::Boolean,
        verbose:     T::Boolean,
      ).returns(T.any(T::Boolean, T::Array[T::Hash[String, T.untyped]]))
    }
    def self.run_rubocop(files, output_type, fix: false, todo: false, except_cops: nil, only_cops: nil,
                         reset_cache: false, debug: false, verbose: false)
      require "rubocop"

      require "rubocops/all"
      # Filters are checked before RuboCop loads the plugins from `.rubocop.yml`.
      require "rubocop/cop/internal_affairs"
      require "rubocop-performance"
      require "rubocop-sorbet"
      require "rubocop/test_prof"

      args = %w[
        --force-exclusion
      ]
      args << "--autocorrect-all" if fix
      args << "--disable-uncorrectable" if todo

      args += ["--extra-details"] if verbose

      rubocop_command = [*HOMEBREW_RUBY_EXEC_ARGS, "--", RUBOCOP]
      base_dir, files = rubocop_target(files, args, rubocop_command)

      args.concat(rubocop_cop_args(except_cops:, only_cops:, custom_config: args.include?("--config")))

      cache_env = rubocop_cache_env(args, reset_cache:)

      args += files

      case output_type
      when :print
        args << "--debug" if debug

        # Don't show the default formatter's progress dots
        # on CI or if only checking a single file.
        args << "--format" << "clang" if ENV["CI"] || files.one? { |f| !f.directory? }

        args << "--color" if Tty.color?

        system cache_env, *rubocop_command, *args, chdir: base_dir
        $CHILD_STATUS.success?
      else
        result = system_command rubocop_command.fetch(0),
                                args:  [*rubocop_command.drop(1), "--format", "json", *args],
                                env:   cache_env,
                                chdir: base_dir
        json = json_result!(result)
        json["files"].each do |file|
          file["path"] = File.absolute_path(file["path"], base_dir)
        end
      end
    end

    sig {
      params(
        except_cops:   T.nilable(T::Array[String]),
        only_cops:     T.nilable(T::Array[String]),
        custom_config: T::Boolean,
      ).returns(T::Array[String])
    }
    private_class_method def self.rubocop_cop_args(except_cops:, only_cops:, custom_config:)
      requested = except_cops || only_cops
      return [] unless requested

      registry = RuboCop::Cop::Registry.global
      # Only the default configuration, `Library/Homebrew/.rubocop.yml`, loads this plugin.
      registry = registry.without_department(:InternalAffairs) if custom_config
      requested = requested.map { |cop| registry.qualified_cop_name(cop.to_s, "") }
      cops = requested.select { |cop| registry.names.include?(cop) || registry.departments.include?(cop.to_sym) }
      if cops.empty?
        return [] if except_cops

        odie "RuboCops #{requested.join(",")} were not found"
      end

      [except_cops ? "--except" : "--only", cops.join(",")]
    end

    sig { params(args: T::Array[String], reset_cache: T::Boolean).returns(T::Hash[String, String]) }
    def self.rubocop_cache_env(args, reset_cache:)
      HOMEBREW_CACHE.mkpath
      cache_dir = HOMEBREW_CACHE.realpath/"style"
      if (!cache_dir.exist? && cache_dir.parent.writable?) || cache_dir.writable?
        args << "--parallel"

        FileUtils.rm_rf cache_dir if reset_cache

        { "XDG_CACHE_HOME" => cache_dir.to_s }
      else
        args << "--cache" << "false"

        {}
      end
    end
    private_class_method :rubocop_cache_env

    sig {
      params(files: T::Array[Pathname], args: T::Array[String],
             rubocop_command: T::Array[T.any(String, Pathname)])
        .returns([T.any(String, Pathname), T::Array[Pathname]])
    }
    def self.rubocop_target(files, args, rubocop_command)
      files.map!(&:expand_path)
      base_dir = Dir.pwd
      if files.blank? || files == [HOMEBREW_REPOSITORY]
        files = [HOMEBREW_LIBRARY_PATH]
        base_dir = HOMEBREW_LIBRARY_PATH
      elsif files.any? { |f| f.to_s.start_with?("#{HOMEBREW_REPOSITORY}/docs") || (f.basename.to_s == "docs") }
        args << "--config" << "#{HOMEBREW_REPOSITORY}/docs/docs_rubocop_style.yml"
      elsif files.any? { |f| f.to_s.start_with? HOMEBREW_LIBRARY_PATH.to_s }
        base_dir = HOMEBREW_LIBRARY_PATH
      elsif (tap_paths = single_tap_paths(files))
        # RuboCop roots its project index at the working directory for this
        # config (see `tap_rubocop_style.yml`). A tap has to be indexed on its
        # own: rooted at `Library`, the index spans every installed tap and the
        # cross-file cops pair one tap's constants and methods with another's as
        # reassignments and duplicates. Use installed paths so the shared
        # config's `Taps/...` exclusions keep matching a symlinked tap.
        args << "--config" << "#{HOMEBREW_LIBRARY}/tap_rubocop_style.yml"
        base_dir, files = tap_paths
        rubocop_command.push("--tap-root", base_dir) if base_dir.symlink?
      else
        args << "--config" << "#{HOMEBREW_LIBRARY}/.rubocop.yml"
        base_dir = HOMEBREW_LIBRARY if files.any? { |f| f.to_s.start_with? HOMEBREW_LIBRARY.to_s }
      end
      [base_dir, files]
    end
    private_class_method :rubocop_target

    sig { params(files: T::Array[Pathname]).returns(T.nilable([Pathname, T::Array[Pathname]])) }
    def self.single_tap_paths(files)
      return if files.empty?

      taps = files.map { |file| Tap.from_path(file) }.uniq
      tap = taps.first
      return [tap.path, files] if tap && taps.length == 1

      # setup-homebrew symlinks the installed tap to the workflow checkout.
      roots = (taps.compact | Tap.installed).map(&:path).select(&:symlink?)
      return if roots.empty? || !files.all?(&:exist?)

      checkout_paths(files, roots)
    end

    sig {
      params(files: T::Array[Pathname], roots: T::Array[Pathname])
        .returns(T.nilable([Pathname, T::Array[Pathname]]))
    }
    private_class_method def self.checkout_paths(files, roots)
      resolved = files.map(&:realpath)
      roots.each do |root|
        checkout = root.realpath
        relative = resolved.map { |file| file.relative_path_from(checkout) }
        next if relative.any? { |file| file.each_filename.first == ".." }

        return [root, relative.map { |file| root/file }.uniq]
      end
      nil
    end
  end
end
