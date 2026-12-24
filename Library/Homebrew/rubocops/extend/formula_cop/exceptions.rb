# typed: strict
# frozen_string_literal: true

module RuboCop
  module Cop
    class FormulaCop
      # Returns the formula tap.
      sig { returns(T.nilable(String)) }
      def formula_tap
        return unless (match_obj = @file_path&.match(%r{(?:/Taps/[\w-]+|^)/(homebrew-[\w-]+)/}))

        match_obj[1]
      end

      # Returns the style exceptions directory from the file path.
      sig { returns(T.nilable(String)) }
      def style_exceptions_dir
        file_directory = File.dirname(@file_path) if @file_path
        return unless file_directory

        # if we're in a sharded subdirectory, look below that.
        directory_name = File.basename(file_directory)
        formula_directory = if directory_name.length == 1 || directory_name == "lib"
          File.dirname(file_directory)
        else
          file_directory
        end

        # if we're in a Formula or HomebrewFormula subdirectory, look below that.
        formula_directory_names = ["Formula", "HomebrewFormula"].freeze
        directory_name = File.basename(formula_directory)
        tap_root_directory = if formula_directory_names.include?(directory_name)
          File.dirname(formula_directory)
        else
          formula_directory
        end

        "#{tap_root_directory}/style_exceptions"
      end

      # Returns whether the given formula exists in the given style exception list.
      # Defaults to the current formula being checked.
      sig { params(list: Symbol, formula: T.nilable(String)).returns(T::Boolean) }
      def tap_style_exception?(list, formula = nil)
        return false if formula_tap.nil? || (exceptions_dir = style_exceptions_dir).nil?

        @tap_style_exceptions = T.let(
          @tap_style_exceptions,
          T.nilable(T::Hash[String, T::Hash[Symbol, T::Array[String]]]),
        )
        @tap_style_exceptions ||= {}
        unless @tap_style_exceptions.key?(exceptions_dir)
          tap_style_exceptions = T.let({}, T::Hash[Symbol, T::Array[String]])
          Pathname.glob("#{exceptions_dir}/*.json").each do |exception_file|
            list_name = exception_file.basename.to_s.chomp(".json").to_sym
            list_contents = begin
              JSON.parse exception_file.read
            rescue JSON::ParserError
              nil
            end
            next if list_contents.nil? || list_contents.none?

            tap_style_exceptions[list_name] = list_contents
          end
          @tap_style_exceptions[exceptions_dir] = tap_style_exceptions
        end

        tap_style_exceptions = @tap_style_exceptions.fetch(exceptions_dir)
        return false unless tap_style_exceptions.key? list

        tap_style_exceptions.fetch(list).include?(formula || @formula_name)
      end

      private

      sig { returns(T::Boolean) }
      def file_path_allowed?
        return true if @file_path.nil? # file_path is nil when source is directly passed to the cop, e.g. in specs

        !@file_path.include?("/Library/Homebrew/test/")
      end
    end
  end
end
