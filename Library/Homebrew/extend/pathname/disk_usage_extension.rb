# typed: strict
# frozen_string_literal: true

require "utils/formatter"

module DiskUsageExtension
  extend T::Helpers

  requires_ancestor { Pathname }

  sig { returns(Integer) }
  def disk_usage
    @disk_usage ||= T.let(nil, T.nilable(Integer))
    return @disk_usage unless @disk_usage.nil?

    @file_count, @disk_usage = compute_disk_usage
    @disk_usage
  end

  sig { returns(Integer) }
  def file_count
    @file_count ||= T.let(nil, T.nilable(Integer))
    return @file_count unless @file_count.nil?

    @file_count, @disk_usage = compute_disk_usage
    @file_count
  end

  sig { returns(String) }
  def abv
    out = +""
    out << "#{Formatter.number_readable(file_count)} files, " if file_count > 1
    out << Formatter.disk_usage_readable(disk_usage).to_s
    out.freeze
  end

  private

  sig { returns([Integer, Integer]) }
  def compute_disk_usage
    if symlink? && !exist?
      file_count = 1
      disk_usage = 0
      return [file_count, disk_usage]
    end

    path = if symlink?
      Utils::Path.resolved_path(Pathname(to_path))
    else
      self
    end

    if path.directory?
      scanned_files = Set.new
      file_count = 0
      disk_usage = 0
      Utils::Path.find_with_lstat(path.to_s) do |entry, stat|
        if stat.directory? || (stat.symlink? && File.directory?(entry))
          disk_usage += stat.size
        else
          file_count += 1 if File.basename(entry) != ".DS_Store"
          # count hardlinks only once.
          disk_usage += stat.size if scanned_files.add?([stat.dev, stat.ino])
        end
      end
    else
      file_count = 1
      disk_usage = path.lstat.size
    end

    [file_count, disk_usage]
  end
end
