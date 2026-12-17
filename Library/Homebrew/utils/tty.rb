# typed: strict
# frozen_string_literal: true

require "io/console"
require "utils/popen"
require "utils/tty/control"

# Various helper functions for interacting with TTYs.
module Tty
  @height = T.let(nil, T.nilable(Integer))
  @width = T.let(nil, T.nilable(Integer))
  @stream = T.let($stdout, T.nilable(T.any(IO, StringIO)))

  COLOR_CODES = T.let(
    {
      red:     31,
      green:   32,
      yellow:  33,
      blue:    34,
      magenta: 35,
      cyan:    36,
      default: 39,
    }.freeze,
    T::Hash[Symbol, Integer],
  )

  STYLE_CODES = T.let(
    {
      reset:         0,
      bold:          1,
      italic:        3,
      underline:     4,
      strikethrough: 9,
      no_underline:  24,
    }.freeze,
    T::Hash[Symbol, Integer],
  )

  SPECIAL_CODES = T.let(
    {
      up:         "1A",
      down:       "1B",
      right:      "1C",
      left:       "1D",
      erase_line: "K",
      erase_char: "P",
    }.freeze,
    T::Hash[Symbol, String],
  )

  CODES = T.let(COLOR_CODES.merge(STYLE_CODES).freeze, T::Hash[Symbol, Integer])

  sig { params(stream: T.any(IO, StringIO), _block: T.proc.params(arg0: T.any(IO, StringIO)).void).void }
  def self.with(stream, &_block)
    previous_stream = @stream
    @stream = T.let(stream, T.nilable(T.any(IO, StringIO)))

    yield stream
  ensure
    @stream = T.let(previous_stream, T.nilable(T.any(IO, StringIO)))
  end

  sig { returns(T.nilable([Integer, Integer])) }
  def self.size
    clear_stale_size!
    @size ||= ($stdin.winsize if $stdin.tty?)
  rescue IOError, SystemCallError
    nil
  end

  # Mark the cached terminal size as stale so it is re-read on next use,
  # e.g. after a resize. Only set a flag as a `SIGWINCH` handler may call
  # this while `size`, `height` or `width` are caching an old value.
  sig { void }
  def self.size_stale!
    @size_stale = T.let(true, T.nilable(T::Boolean))
  end

  sig { returns(Integer) }
  def self.height
    size&.first || @height ||= Utils.popen_read_text("/usr/bin/tput", "lines", err: File::NULL).presence&.to_i || 40
  end

  # Keep in sync with `columns` in Library/Homebrew/utils/tty.sh.
  sig { returns(Integer) }
  def self.width
    size&.second || @width ||= Utils.popen_read_text("/usr/bin/tput", "cols", err: File::NULL).presence&.to_i || 80
  end

  sig { returns(String) }
  def self.current_escape_sequence
    return "" if @escape_sequence.nil?

    "\033[#{@escape_sequence.join(";")}m"
  end

  sig { void }
  def self.reset_escape_sequence!
    @escape_sequence = T.let(nil, T.nilable(T::Array[Integer]))
  end

  CODES.each do |name, code|
    define_singleton_method(name) do
      @escape_sequence ||= T.let([], T.nilable(T::Array[Integer]))
      @escape_sequence << code
      self
    end
  end

  SPECIAL_CODES.each do |name, code|
    define_singleton_method(name) do
      @stream = T.let($stdout, T.nilable(T.any(IO, StringIO)))
      if @stream&.tty?
        "\033[#{code}"
      else
        ""
      end
    end
  end

  sig { returns(String) }
  def self.to_s
    return "" unless color?

    current_escape_sequence
  ensure
    reset_escape_sequence!
  end

  sig { returns(T::Boolean) }
  def self.color?
    require "env_config"

    return false if Homebrew::EnvConfig.no_color?
    return true if Homebrew::EnvConfig.color?
    return false if @stream.blank?

    @stream.tty?
  end

  sig { void }
  def self.clear_stale_size!
    return unless @size_stale

    @size_stale = false
    @size = T.let(nil, T.nilable([Integer, Integer]))
    @height = nil
    @width = nil
  end
  private_class_method :clear_stale_size!
end
