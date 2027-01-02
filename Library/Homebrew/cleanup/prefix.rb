# typed: strict
# frozen_string_literal: true

module Homebrew
  class Cleanup
    sig { void }
    def cleanup_python_site_packages
      pyc_files = Hash.new { |h, k| h[k] = [] }
      seen_non_pyc_file = Hash.new { |h, k| h[k] = false }
      unused_pyc_files = []

      HOMEBREW_PREFIX.glob("lib/python*/site-packages").each do |site_packages|
        site_packages.each_child do |child|
          next unless child.directory?
          # TODO: Work out a sensible way to clean up `pip`'s, `setuptools`' and `wheel`'s
          #       `{dist,site}-info` directories. Alternatively, consider always removing
          #       all `-info` directories, because we may not be making use of them.
          next if child.basename.to_s.end_with?("-info")

          # Clean up old *.pyc files in the top-level __pycache__.
          if child.basename.to_s == "__pycache__"
            child.find do |path|
              next if path.extname != ".pyc"
              next unless self.class.prune?(path, days)

              unused_pyc_files << path
            end

            next
          end

          # Look for directories that contain only *.pyc files.
          child.find do |path|
            next if path.directory?

            if path.extname == ".pyc"
              pyc_files[child] << path
            else
              seen_non_pyc_file[child] = true
              break
            end
          end
        end
      end

      unused_pyc_files += pyc_files.reject { |k,| seen_non_pyc_file[k] }
                                   .values
                                   .flatten
      return if unused_pyc_files.blank?

      unused_pyc_files.each do |pyc|
        cleanup_path(pyc) { pyc.unlink }
      end
    end

    sig { void }
    def prune_prefix_symlinks_and_directories
      ObserverPathnameExtension.reset_counts!

      dirs = []
      children_count = {}

      prefix_subdirectories = Keg.prefix_subdirectories
      prefix_subdirectories.each do |dir|
        next unless dir.directory?

        Utils::Path.find_with_lstat(dir) do |path_string, stat|
          next if !stat.symlink? && !stat.directory?

          path = Pathname(path_string)
          path.extend(ObserverPathnameExtension)
          if stat.symlink?
            prune_broken_link(path, children_count)
          elsif prefix_subdirectories.exclude?(path)
            dirs << path
            children_count[path] = Dir.children(path_string).length if dry_run?
          end
        end
      end

      dirs.reverse_each do |d|
        if !dry_run?
          rmdir_if_possible(d)
        elsif children_count[d].zero?
          puts "Would remove (empty directory): #{d}"
          children_count[d.dirname] -= 1 if children_count.key?(d.dirname)
        end
      end

      prune_caskroom_symlinks

      report_pruned_paths
    end

    private

    sig { void }
    def report_pruned_paths
      return if dry_run?

      return if ObserverPathnameExtension.total.zero?

      n, d = ObserverPathnameExtension.counts
      print "Pruned #{n} symbolic links "
      print "and #{d} directories " if d.positive?
      puts "from #{HOMEBREW_PREFIX}"
    end

    sig { params(path: Pathname, children_count: T::Hash[Pathname, Integer]).void }
    def prune_broken_link(path, children_count)
      return if resolved_path_exists?(path)

      if dry_run?
        puts "Would remove (broken link): #{path}"
        if (count = children_count[path.dirname])
          children_count[path.dirname] = count - 1
        end
      else
        if path.to_s.match?(Keg::INFOFILE_RX)
          Utils::Path.uninstall_info(path, verbose: ObserverPathnameExtension.verbose?)
        end
        path.unlink
      end
    end

    sig { void }
    def prune_caskroom_symlinks
      require "cask/caskroom"
      return unless Cask::Caskroom.path.directory?

      Cask::Caskroom.path.each_child do |path|
        path.extend(ObserverPathnameExtension)
        next if !path.symlink? || resolved_path_exists?(path)

        if dry_run?
          puts "Would remove (broken link): #{path}"
        else
          path.unlink
        end
      end
    end
  end
end
