# typed: strict
# frozen_string_literal: true

require "utils/string_inreplace_extension"

module Utils
  # Helper functions for replacing text in files in-place.
  module Inreplace
    # Error during text replacement.
    class Error < RuntimeError
      sig { params(errors: T::Hash[String, T::Array[String]]).void }
      def initialize(errors)
        formatted_errors = errors.reduce(+"inreplace failed\n") do |s, (path, errs)|
          s << "#{path}:\n" << errs.map { |e| "  #{e}\n" }.join
        end
        super formatted_errors.freeze
      end
    end

    # Sometimes we have to change a bit before we install. Mostly we
    # prefer a patch, but if you need the {Formula#prefix prefix} of
    # this formula in the patch you have to resort to `inreplace`,
    # because in the patch you don't have access to any variables
    # defined by the formula, as only `HOMEBREW_PREFIX` is available
    # in the {DATAPatch embedded patch}.
    #
    # ### Examples
    #
    # `inreplace` supports regular expressions:
    #
    # ```ruby
    # inreplace "somefile.cfg", /look[for]what?/, "replace by #{bin}/tool"
    # ```
    #
    # `inreplace` supports blocks:
    #
    # ```ruby
    # inreplace "Makefile" do |s|
    #   s.gsub! "/usr/local", HOMEBREW_PREFIX.to_s
    # end
    # ```
    #
    # @see StringInreplaceExtension
    # @api public
    sig {
      params(
        paths:        T.any(T::Enumerable[T.any(String, Pathname)], String, Pathname),
        before:       T.nilable(T.any(Pathname, Regexp, String)),
        after:        T.nilable(T.any(Pathname, String, Symbol)),
        audit_result: T::Boolean,
        global:       T::Boolean,
        block:        T.nilable(T.proc.params(s: StringInreplaceExtension).void),
      ).void
    }
    def self.inreplace(paths, before = nil, after = nil, audit_result: true, global: true, &block)
      paths = Array(paths)
      after &&= after.to_s
      before = before.to_s if before.is_a?(Pathname)

      errors = {}

      errors["`paths` (first) parameter"] = ["`paths` was empty"] if paths.all?(&:blank?)

      paths.each do |path|
        str = File.binread(path)
        s = StringInreplaceExtension.new(str)

        replace_string(s, before, after, audit_result:, global:, &block)

        (errors[path.to_s] ||= []).concat(s.errors) unless s.errors.empty?

        Pathname(path).atomic_write(s.inreplace_string)
      end

      raise Utils::Inreplace::Error, errors if errors.present?
    end

    sig {
      params(string: StringInreplaceExtension, before: T.nilable(T.any(Regexp, String)), after: T.nilable(String),
             audit_result: T::Boolean, global: T::Boolean,
             block: T.nilable(T.proc.params(s: StringInreplaceExtension).void))
        .void
    }
    private_class_method def self.replace_string(string, before, after, audit_result:, global:, &block)
      if before.nil? && after.nil?
        raise ArgumentError, "Must supply a block or before/after params" unless block

        yield string
      elsif before.nil? || after.nil?
        raise ArgumentError, "Must supply both before and after params"
      elsif global
        string.gsub!(before, after, audit_result:)
      else
        string.sub!(before, after, audit_result:)
      end
    end
  end
end
