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

    diff.each_line do |line|
      status, *paths = line.split
      next if status.nil?

      next unless paths.last&.end_with?(".rb")

      cask = paths.any? { |p| tap.cask_file?(p) }
      formula = paths.any? do |p|
        tap.formula_file?(p) ||
          # Need to check for case where Formula directory was deleted
          (status == "D" && File.fnmatch?("{Homebrew,}Formula/**/*.rb", p, File::FNM_EXTGLOB | File::FNM_PATHNAME))
      end
      next if !cask && !formula

      full_name = tap.formula_file_to_name(Pathname.new(paths.first))
      if status.match?(/^R\d{0,3}/)
        new_name = tap.formula_file_to_name(Pathname.new(paths.last))
        # Don't report formulae that are moved within a tap but not renamed.
        next if full_name == new_name

        record_rename(@report[:DC], @report[:AC], full_name, new_name) if cask
        record_rename(@report[:D], @report[:A], full_name, new_name) if formula
        next
      end
      next unless %w[A D M].include?(status)

      @report[:"#{status}C"] << full_name if cask
      next unless formula

      if status == "M" || tap.tap_migrations[Utils.name_from_full_name(full_name)].blank?
        @report[status.to_sym] << full_name
      elsif status == "D"
        # Retain deleted formulae for tap migrations separately to avoid reporting as deleted
        @report[:T] << full_name
      end
    end

    renamed_casks = Set.new
    @report[:DC].each do |old_full_name|
      old_name = Utils.name_from_full_name(old_full_name)
      new_name = tap.cask_renames[old_name]
      next unless new_name

      new_full_name = if tap.core_cask_tap?
        new_name
      else
        "#{tap}/#{new_name}"
      end

      renamed_casks << [old_full_name, new_full_name] if @report[:AC].include?(new_full_name)
    end

    @report[:AC].each do |new_full_name|
      new_name = Utils.name_from_full_name(new_full_name)
      old_name = tap.cask_renames.key(new_name)
      next unless old_name

      old_full_name = if tap.core_cask_tap?
        old_name
      else
        "#{tap}/#{old_name}"
      end

      renamed_casks << [old_full_name, new_full_name]
    end

    if renamed_casks.any?
      @report[:AC] -= renamed_casks.map(&:last)
      @report[:DC] -= renamed_casks.map(&:first)
      @report[:RC] = renamed_casks.to_a
    end

    renamed_formulae = Set.new
    @report[:D].each do |old_full_name|
      old_name = Utils.name_from_full_name(old_full_name)
      new_name = tap.formula_renames[old_name]
      next unless new_name

      new_full_name = if tap.core_tap?
        new_name
      else
        "#{tap}/#{new_name}"
      end

      renamed_formulae << [old_full_name, new_full_name] if @report[:A].include? new_full_name
    end

    @report[:A].each do |new_full_name|
      new_name = Utils.name_from_full_name(new_full_name)
      old_name = tap.formula_renames.key(new_name)
      next unless old_name

      old_full_name = if tap.core_tap?
        old_name
      else
        "#{tap}/#{old_name}"
      end

      renamed_formulae << [old_full_name, new_full_name]
    end

    if renamed_formulae.any?
      @report[:A] -= renamed_formulae.map(&:last)
      @report[:D] -= renamed_formulae.map(&:first)
      @report[:R] = renamed_formulae.to_a
    end

    # If any formulae/casks are marked as added and deleted, remove them from
    # the report as we've not detected things correctly.
    if (added_and_deleted_formulae = (@report[:A] & @report[:D]).presence)
      @report[:A] -= added_and_deleted_formulae
      @report[:D] -= added_and_deleted_formulae
    end
    if (added_and_deleted_casks = (@report[:AC] & @report[:DC]).presence)
      @report[:AC] -= added_and_deleted_casks
      @report[:DC] -= added_and_deleted_casks
    end

    @report
  end
end
