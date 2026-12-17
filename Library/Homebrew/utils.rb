# typed: strict
# frozen_string_literal: true

require_relative "utils/names"
require_relative "utils/serialization"

module Utils
  # Removes the rightmost segment from the constant expression in the string.
  #
  #   deconstantize('Net::HTTP')   # => "Net"
  #   deconstantize('::Net::HTTP') # => "::Net"
  #   deconstantize('String')      # => ""
  #   deconstantize('::String')    # => ""
  #   deconstantize('')            # => ""
  #
  # See also #demodulize.
  # @see https://github.com/rails/rails/blob/b0dd7c7/activesupport/lib/active_support/inflector/methods.rb#L247-L258
  #   `ActiveSupport::Inflector.deconstantize`
  sig { params(path: String).returns(String) }
  def self.deconstantize(path)
    path.rpartition("::").first
  end

  # Removes the module part from the expression in the string.
  #
  #   demodulize('ActiveSupport::Inflector::Inflections') # => "Inflections"
  #   demodulize('Inflections')                           # => "Inflections"
  #   demodulize('::Inflections')                         # => "Inflections"
  #   demodulize('')                                      # => ""
  #
  # See also #deconstantize.
  # @see https://github.com/rails/rails/blob/b0dd7c7/activesupport/lib/active_support/inflector/methods.rb#L230-L245
  #   `ActiveSupport::Inflector.demodulize`
  # @raise [ArgumentError] if the provided path is nil
  sig { params(path: T.nilable(String)).returns(String) }
  def self.demodulize(path)
    raise ArgumentError, "No constant path provided" if path.nil?

    path.rpartition("::").last
  end

  # Maps `items` to `block` results with one thread per item, so that
  # blocking waits (subprocesses, network requests) overlap instead of
  # accumulating serially. Results keep the order of `items`. If multiple
  # blocks raise, the exception re-raised by `Thread#value` is the earliest
  # in `items` order (not necessarily the chronologically first failure) and
  # other blocks may still run to completion. Only worthwhile when each block
  # spends its time waiting: the GVL serializes Ruby execution.
  sig {
    type_parameters(:Item, :Result)
      .params(
        items: T::Enumerable[T.type_parameter(:Item)],
        block: T.proc.params(item: T.type_parameter(:Item)).returns(T.type_parameter(:Result)),
      ).returns(T::Array[T.type_parameter(:Result)])
  }
  def self.parallel_map(items, &block)
    threads = items.map do |item|
      Thread.new do
        # The exception is re-raised by `Thread#value`; don't also report it.
        Thread.current.report_on_exception = false
        yield(item)
      end
    end
    threads.map { |thread| T.cast(thread.value, T.type_parameter(:Result)) }
  end

  # A lightweight alternative to `ActiveSupport::Inflector.pluralize`:
  # Combines `stem` with the `singular` or `plural` suffix based on `count`.
  # Adds a prefix of the count value if `include_count` is set to true.
  sig {
    params(stem: String, count: Integer, plural: String, singular: String, include_count: T::Boolean).returns(String)
  }
  def self.pluralize(stem, count, plural: "s", singular: "", include_count: false)
    case stem
    when "formula"
      plural = "e"
    when "dependency", "try"
      stem = stem.delete_suffix("y")
      plural = "ies"
      singular = "y"
    end

    prefix = include_count ? "#{count} " : ""
    suffix = if count == 1
      singular
    else
      plural
    end
    "#{prefix}#{stem}#{suffix}"
  end

  # Sleeps for an exponentially increasing wait (`base ** try` seconds), yielding
  # the wait time first so callers can print a message before sleeping.
  sig { params(try: Integer, base: Integer, _blk: T.nilable(T.proc.params(wait: Integer).void)).void }
  def self.exponential_backoff_sleep(try, base: 2, &_blk)
    wait = base.pow(try)
    yield wait if block_given?
    sleep wait
  end

  sig { params(author: String).returns({ email: String, name: String }) }
  def self.parse_author!(author)
    match_data = /^(?<name>[^<]+?)[ \t]*<(?<email>[^>]+?)>$/.match(author)
    if match_data
      name = match_data[:name]
      email = match_data[:email]
    end
    raise UsageError, "Unable to parse name and email." if name.nil? || email.nil?

    { name:, email: }
  end

  # Makes an underscored, lowercase form from the expression in the string.
  #
  # Changes '::' to '/' to convert namespaces to paths.
  #
  #   underscore('ActiveModel')         # => "active_model"
  #   underscore('ActiveModel::Errors') # => "active_model/errors"
  #
  # @see https://github.com/rails/rails/blob/v6.1.7.2/activesupport/lib/active_support/inflector/methods.rb#L81-L100
  #   `ActiveSupport::Inflector.underscore`
  sig { params(camel_cased_word: T.any(String, Symbol)).returns(String) }
  def self.underscore(camel_cased_word)
    return camel_cased_word.to_s unless /[A-Z-]|::/.match?(camel_cased_word)

    word = camel_cased_word.to_s.gsub("::", "/")
    word.gsub!(/[A-Z](?=[A-Z][a-z])|[a-z\d](?=[A-Z])/, '\0_')
    word.tr!("-", "_")
    word.downcase!
    word
  end

  INVALID_PATH_COMPONENTS = ["", ".", ".."].freeze

  SAFE_FILENAME_REGEX = /[[:cntrl:]#{Regexp.escape("#{File::SEPARATOR}#{File::ALT_SEPARATOR}")}]/o
  private_constant :SAFE_FILENAME_REGEX

  sig { params(basename: String).returns(T::Boolean) }
  def self.safe_filename?(basename)
    !SAFE_FILENAME_REGEX.match?(basename)
  end

  sig { params(basename: String).returns(String) }
  def self.safe_filename(basename)
    basename.gsub(SAFE_FILENAME_REGEX, "")
  end
end
