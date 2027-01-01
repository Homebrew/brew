# typed: strict
# frozen_string_literal: true

class Reporter
  sig { params(auto_update: T::Boolean).returns(Report) }
  def report(auto_update: false)
    return @report if @report

    @report = {
      A: [], AC: [], D: [], DC: [], M: [], MC: [], R: T.let([], T::Array[[String, String]]),
      RC: T.let([], T::Array[[String, String]]), T: []
    }
    return @report unless updated?

    record_changes(@report)

    if @report[:AC].any? || @report[:DC].any?
      reconcile_changes(@report[:AC], @report[:DC], @report[:RC], tap.cask_renames, core: tap.core_cask_tap?)
    end
    if @report[:A].any? || @report[:D].any?
      reconcile_changes(@report[:A], @report[:D], @report[:R], tap.formula_renames, core: tap.core_tap?)
    end
    @report
  end

  private

  sig { params(report: Report).void }
  def record_changes(report)
    diff.each_line do |line|
      status, *paths = line.split
      next if status.nil?

      next unless paths.last&.end_with?(".rb", ".jsonc")

      cask = paths.any? { |p| tap.cask_file?(p) }
      formula = formula_change?(paths, status)
      next if !cask && !formula

      full_name = tap.formula_file_to_name(Pathname.new(paths.first))
      if status.match?(/^R\d{0,3}/)
        record_path_rename(report, paths, full_name, cask:, formula:)
        next
      end
      next unless %w[A D M].include?(status)

      report[:"#{status}C"] << full_name if cask
      next unless formula

      if status == "M" || tap.tap_migrations[Utils.name_from_full_name(full_name)].blank?
        report[status.to_sym] << full_name
      elsif status == "D"
        # Retain deleted formulae for tap migrations separately to avoid reporting as deleted
        report[:T] << full_name
      end
    end
  end

  sig {
    params(report: Report, paths: T::Array[String], full_name: String, cask: T::Boolean, formula: T::Boolean)
      .void
  }
  def record_path_rename(report, paths, full_name, cask:, formula:)
    new_name = tap.formula_file_to_name(Pathname.new(paths.last))
    # Don't report formulae that are moved within a tap but not renamed.
    return if full_name == new_name

    record_rename(report[:DC], report[:AC], full_name, new_name) if cask
    record_rename(report[:D], report[:A], full_name, new_name) if formula
  end

  sig { params(paths: T::Array[String], status: String).returns(T::Boolean) }
  def formula_change?(paths, status)
    paths.any? do |p|
      tap.formula_file?(p) ||
        # Need to check for case where Formula directory was deleted
        (status == "D" && File.fnmatch?("{Homebrew,}Formula/**/*.rb", p, File::FNM_EXTGLOB | File::FNM_PATHNAME))
    end
  end

  sig {
    params(added: T::Array[String], deleted: T::Array[String], renamed: T::Array[[String, String]],
           renames: T::Hash[String, String], core: T::Boolean).void
  }
  def reconcile_changes(added, deleted, renamed, renames, core:)
    prefix = core ? "" : "#{tap}/"
    deleted.each do |old_name|
      new_name = renames[Utils.name_from_full_name(old_name)]
      next unless new_name

      full_name = "#{prefix}#{new_name}"
      renamed << [old_name, full_name] if added.include?(full_name)
    end
    added.each do |new_name|
      old_name = renames.key(Utils.name_from_full_name(new_name))
      renamed << ["#{prefix}#{old_name}", new_name] if old_name
    end
    renamed.uniq!
    added.replace(added - renamed.map(&:last))
    deleted.replace(deleted - renamed.map(&:first))

    # Ignore formulae or casks incorrectly reported as both added and deleted.
    both = added & deleted
    added.replace(added - both)
    deleted.replace(deleted - both)
  end
end
