# typed: strict
# frozen_string_literal: true

require "system_command"

module Homebrew
  class Cleanup
    sig { void }
    def cleanup_portable_ruby
      vendor_dir = HOMEBREW_LIBRARY/"Homebrew/vendor"
      portable_ruby_latest_version = (vendor_dir/"portable-ruby-version").read.chomp

      portable_rubies_to_remove = []
      Pathname.glob(vendor_dir/"portable-ruby/*.*").select(&:directory?).each do |path|
        next if portable_ruby_latest_version == path.basename.to_s && !use_system_ruby?

        portable_rubies_to_remove << path
      end

      return if portable_rubies_to_remove.empty?

      bundler_paths = (vendor_dir/"bundle/ruby").children.select do |child|
        basename = child.basename.to_s

        next false if basename == ".homebrew_gem_groups"
        next true unless child.directory?

        major_minor = Version.new(portable_ruby_latest_version).major_minor
        [
          "#{major_minor}.0",
          RbConfig::CONFIG["ruby_version"],
        ].uniq.exclude?(basename)
      end

      bundler_paths.each do |bundler_path|
        if dry_run?
          puts Utils.popen_read("git", "-C", HOMEBREW_REPOSITORY, "clean", "-nx", bundler_path).chomp
        else
          puts Utils.popen_read("git", "-C", HOMEBREW_REPOSITORY, "clean", "-ffqx", bundler_path).chomp
        end
      end

      portable_rubies_to_remove.each do |portable_ruby|
        cleanup_path(portable_ruby) { FileUtils.rm_r(portable_ruby) }
      end
    end

    sig { returns(T::Boolean) }
    def use_system_ruby?
      return false if Homebrew::EnvConfig.force_vendor_ruby?

      system_ruby_candidates.uniq.any? do |ruby|
        # A Ruby installed by Homebrew can disappear during an upgrade.
        next false if child_of?(resolve_symlinks(HOMEBREW_CELLAR), ruby.realpath)

        SystemCommand.quiet_system ruby, "--enable-frozen-string-literal", "--disable=gems,did_you_mean,rubyopt",
                                   HOMEBREW_LIBRARY_PATH/"utils/ruby_check_version_script.rb", RUBY_VERSION
      end
    end

    sig { returns(T::Array[Pathname]) }
    def system_ruby_candidates = []

    sig { void }
    def cleanup_bootsnap
      bootsnap = cache/"bootsnap"
      return unless bootsnap.directory?

      bootsnap.each_child do |subdir|
        cleanup_path(subdir) { FileUtils.rm_r(subdir) } if subdir.basename.to_s != Homebrew::Bootsnap.key
      end
    end
  end
end
