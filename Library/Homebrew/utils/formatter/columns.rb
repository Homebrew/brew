# typed: strict
# frozen_string_literal: true

module Formatter
  # Align version changes into columns: `name  old -> new` or `name  version`, followed by the download size
  # like `(2.4MB)` in its own column.
  sig { params(changes: T::Array[VersionChange]).returns(T::Array[String]) }
  def self.version_changes(changes)
    name_width = changes.map { |change| change.name.length }.max || 0
    separator = (changes.one? ? " " : "  ")
    old_width = changes.map { |change| (change.old_version || change.new_version).length }.max || 0
    new_width = changes.filter_map { |change| change.new_version.length if change.old_version }.max || 0
    # Keep full versions in redirected output or when the terminal width is unknown.
    if $stdout.tty? && Tty.width.positive?
      # Reserve space for names, separators, size parentheses and the upgrade arrow.
      available_width = Tty.width - name_width - separator.length
      size_width = changes.filter_map { |change| change.size&.length }.max
      size_parentheses_width = 2
      available_width -= size_width + size_parentheses_width + separator.length if size_width
      upgrade_arrow_width = 4
      available_width -= upgrade_arrow_width if new_width.positive?

      # Keep room for XXX.YYY.ZZZ plus "...", even if a very narrow terminal must wrap.
      minimum_version_width = 14
      # Share space evenly, letting a long version use space left by a short one.
      old_width = [old_width, [available_width - new_width, available_width / 2, minimum_version_width].max].min
      new_width = [available_width - old_width, minimum_version_width].max
    end

    versions = changes.map do |change|
      old_version = change.old_version
      next truncate(change.new_version, max: old_width) unless old_version

      previous_version = truncate(old_version, max: old_width).ljust(old_width)
      "#{previous_version} -> #{truncate(change.new_version, max: new_width)}"
    end
    versions_width = versions.map(&:length).max || 0

    changes.each_with_index.map do |change, index|
      size = "(#{change.size})" if change.size
      [change.name.ljust(name_width), versions.fetch(index).ljust(versions_width), size].join(separator).rstrip
    end
  end

  # Layout objects in columns that fit the current terminal width.
  #
  # @api internal
  sig { params(objects: T::Array[String], gap_size: Integer, min_width: Integer).returns(String) }
  def self.columns(objects, gap_size: 2, min_width: 0)
    objects = objects.flatten.map(&:to_s)

    fallback = proc do
      return objects.join("\n").concat("\n")
    end

    fallback.call if objects.empty?
    fallback.call unless $stdout.tty?

    console_width = Tty.width
    object_lengths = objects.map { |obj| Tty.strip_ansi(obj).length }
    max_length = [*object_lengths, min_width].max || 0
    cols = (console_width + gap_size) / (max_length + gap_size)

    fallback.call if cols < 2

    rows = (objects.count + cols - 1) / cols
    cols = (objects.count + rows - 1) / rows if min_width.zero? # avoid empty trailing columns
    col_width = ((console_width + gap_size) / cols) - gap_size

    gap_string = "".rjust(gap_size)

    output = +""

    rows.times do |row_index|
      item_indices_for_row = row_index.step(objects.size - 1, rows).to_a
      item_indices_for_row = T.cast(item_indices_for_row, T::Array[Integer])

      first_n = item_indices_for_row.first(item_indices_for_row.size - 1).map do |index|
        objects.fetch(index) + "".rjust(col_width - object_lengths.fetch(index))
      end

      # don't add trailing whitespace to last column
      last = objects.values_at(item_indices_for_row.fetch(-1))

      output.concat((first_n + last)
            .join(gap_string))
            .concat("\n")
    end

    output.freeze
  end
end
