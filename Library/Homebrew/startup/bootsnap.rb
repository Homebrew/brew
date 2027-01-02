# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bootsnap
    # This is the default Bundler group and its transitive dependencies.
    # Keep it in sync with the dependency check in `vendor-gems`.
    CORE_GEM_NAMES = %w[
      bindata
      concurrent-ruby
      elftools
      logger
      patchelf
      plist
      ruby-macho
      sorbet-runtime
    ].freeze
    private_constant :CORE_GEM_NAMES

    #: -> Array[String]
    def self.core_gem_names = CORE_GEM_NAMES

    #: -> Array[String]
    private_class_method def self.gem_directories
      Dir.children(File.join(Gem.paths.path, "gems")).sort
    end

    #: -> String
    def self.key
      @key ||= begin
        require "digest/sha2"

        checksum = Digest::SHA256.new
        checksum << RUBY_VERSION
        checksum << RUBY_PLATFORM
        # Processes started before a gem installation must not overwrite the
        # load path cache used by processes started after it.
        checksum << gem_directories.join(",")

        checksum.hexdigest
      end #: String?
    end

    #: -> String
    private_class_method def self.cache_dir
      cache = ENV.fetch("HOMEBREW_CACHE", nil) || ENV.fetch("HOMEBREW_DEFAULT_CACHE", nil)
      raise "Needs `$HOMEBREW_CACHE` or `$HOMEBREW_DEFAULT_CACHE`!" if cache.nil? || cache.empty?

      File.join(cache, "bootsnap", key)
    end

    #: -> String
    private_class_method def self.load_path_cache
      File.join(cache_dir, "bootsnap/load-path-cache")
    end

    #: -> Array[String]
    private_class_method def self.ignore_directories
      # We never do `require "vendor/bundle/ruby/..."` or `require "vendor/portable-ruby/..."`,
      # so let's slim the cache a bit by excluding them.
      # Note that gems within `bundle/ruby` will still be cached - these are when directory walking down from above.
      [
        (HOMEBREW_LIBRARY_PATH/"vendor/bundle/ruby").to_s,
        (HOMEBREW_LIBRARY_PATH/"vendor/portable-ruby").to_s,
      ]
    end

    #: -> bool
    private_class_method def self.enabled?
      !ENV["HOMEBREW_BOOTSNAP_GEM_PATH"].to_s.empty? && ENV["HOMEBREW_NO_BOOTSNAP"].nil?
    end

    #: (?compile_cache: bool) -> void
    def self.load!(compile_cache: true)
      return unless enabled?

      begin
        require ENV.fetch("HOMEBREW_BOOTSNAP_GEM_PATH")
      rescue LoadError
        return
      end

      readonly = ENV.key?("HOMEBREW_BOOTSNAP_READONLY")
      installed_gem_directories = gem_directories.join(",")
      gem_directories_cache = File.join(cache_dir, "bootsnap/gem-directories")
      cached_gem_directories = begin
        File.read(gem_directories_cache)
      # Landlock denies reading a file but not checking that it exists.
      rescue Errno::EACCES, Errno::ENOENT, Errno::EPERM
        nil
      end
      if cached_gem_directories != installed_gem_directories
        return if readonly

        # Bootsnap treats gem load paths as immutable, so invalidate their index
        # when the installed gems change.
        require "fileutils"
        FileUtils.rm_f load_path_cache
        FileUtils.mkdir_p File.dirname(gem_directories_cache)
        File.write(gem_directories_cache, installed_gem_directories)
      end

      ::Bootsnap.setup(
        cache_dir:,
        ignore_directories:,
        readonly:,
        # In development environments the bootsnap compilation cache is
        # generated on the fly when source files are loaded.
        # https://github.com/Shopify/bootsnap?tab=readme-ov-file#precompilation
        development_mode:   true,
        load_path_cache:    true,
        # Ruby refuses InstructionSequence#to_binary while Coverage is active.
        compile_cache_iseq: compile_cache && ENV["HOMEBREW_TESTS_COVERAGE"].nil?,
        compile_cache_yaml: compile_cache,
      )
    end

    #: -> void
    def self.reset!
      return unless enabled?

      ::Bootsnap.unload_cache!
      # Gem changes invalidate resolution, but compiled files validate themselves
      # against their source contents, so only discard the persisted load path.
      require "fileutils"
      FileUtils.rm_f load_path_cache unless ENV.key?("HOMEBREW_BOOTSNAP_READONLY")
      @key = nil

      load!(compile_cache: false)
    end

    # Compile caches for the load graphs of common commands in a detached
    # background process, so the next `brew` command doesn't pay the cost of
    # compiling caches for Ruby files changed by e.g. `brew update`.
    #: -> void
    def self.prewarm!
      return unless enabled?
      return if ENV["HOMEBREW_TESTS"]

      pid = Process.spawn(
        *HOMEBREW_RUBY_EXEC_ARGS,
        "-I", $LOAD_PATH.join(File::PATH_SEPARATOR),
        "-rglobal", "-rcmd/install", "-rcmd/fetch", "-rcmd/upgrade",
        "-e", "",
        in: File::NULL, out: File::NULL, err: File::NULL, pgroup: true
      )
      Process.detach(pid)
    rescue SystemCallError
      nil
    end
  end
end

Homebrew::Bootsnap.load!
