# typed: strict
# frozen_string_literal: true

module Tty
  TERMINAL_CONTROL_SEQUENCE = %r{
      (?:\e\]|\u009D).*?(?:\a|\e\\|\u009C|\z) |
      (?:\e[P^_X]|\u0090|\u0098|\u009E|\u009F).*?(?:\e\\|\u009C|\z) |
      (?:\e\[|\u009B)[0-?]*[\x20-/]*[@-~] |
      \e[\x20-/]*[@-~] |
      \e |
      [\u0080-\u009F] |
      [\a\r]
    }mx
  private_constant :TERMINAL_CONTROL_SEQUENCE

  BINARY_TERMINAL_CONTROL_SEQUENCE = /
      (?:\x1B\]|\x9D).*?(?:\x07|\x1B\\|\x9C|\z) |
      (?:\x1B[P^_X]|\x90|\x98|\x9E|\x9F).*?(?:\x1B\\|\x9C|\z) |
      (?:\x1B\[|\x9B)[0-?]*[\x20-\x2F]*[@-~] |
      \x1B[\x20-\x2F]*[@-~] |
      \x1B |
      [\x80-\x9F] |
      [\x07\r]
    /mnx
  private_constant :BINARY_TERMINAL_CONTROL_SEQUENCE

  sig { params(string: String).returns(String) }
  def self.strip_ansi(string)
    if string.ascii_only? || (string.encoding == Encoding::UTF_8 && string.valid_encoding?)
      string.gsub(TERMINAL_CONTROL_SEQUENCE, "")
    else
      string.b.gsub(BINARY_TERMINAL_CONTROL_SEQUENCE, "".b).force_encoding(string.encoding)
    end
  end

  # Simulates a terminal rendering `\r` overwrites (e.g. curl's `--progress-bar`).
  sig { params(string: String).returns(String) }
  def self.collapse_carriage_returns(string)
    string.split("\n", -1).map do |line|
      # `\r` resets the cursor, it doesn't erase, so keep the last non-empty segment.
      line.split("\r", -1).reject(&:empty?).last || ""
    end.join("\n")
  end

  sig { params(line_count: Integer).returns(String) }
  def self.move_cursor_up_beginning(line_count)
    "\033[#{line_count}F"
  end

  sig { returns(String) }
  def self.move_cursor_beginning
    "\033[0G"
  end

  sig { params(line_count: Integer).returns(String) }
  def self.move_cursor_down(line_count)
    "\033[#{line_count}B"
  end

  sig { returns(String) }
  def self.clear_to_end
    "\033[K"
  end

  sig { returns(String) }
  def self.clear_to_end_of_screen
    "\033[J"
  end

  sig { returns(String) }
  def self.hide_cursor
    "\033[?25l"
  end

  sig { returns(String) }
  def self.show_cursor
    "\033[?25h"
  end

  # Save auto-wrap mode and disable it so echoed input cannot wrap a progress row.
  sig { returns(String) }
  def self.disable_line_wrap
    "\033[?7s\033[?7l"
  end

  # Enable wrapping as a fallback for terminals that ignore mode save/restore.
  sig { returns(String) }
  def self.restore_line_wrap
    "\033[?7h\033[?7r"
  end

  sig { returns(String) }
  def self.begin_synchronized_update
    "\033[?2026h"
  end

  sig { returns(String) }
  def self.end_synchronized_update
    "\033[?2026l"
  end

  sig { params(string: String).returns(String) }
  def self.truncate(string)
    w = width
    return string.to_s if w.zero?

    string.to_s[0, w - 4] || ""
  end
end
