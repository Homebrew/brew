# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Bottle
      # `strings -` uses locale-dependent `isprint()`, so a match can contain invalid
      # UTF-8. Scrub it instead of dropping it, or a build prefix could go undetected.
      sig { params(match: String, relative_path: Pathname, offset: String).returns(String) }
      def binary_relocation_diagnostic_string(match, relative_path, offset)
        utf8_match = match.dup.force_encoding(Encoding::UTF_8)
        return utf8_match if utf8_match.valid_encoding?

        opoo "Scrubbing string with invalid encoding in #{relative_path} at offset 0x#{offset}"
        utf8_match.scrub
      end

      private

      sig {
        params(string: String, keg: Keg, ignores: T::Array[Regexp],
               runtime_names: T.nilable(T::Array[String]),
               binary_relocation_files: T::Array[Pathname],
               binary_relocation_diagnostics: T::Array[T::Hash[String, T.any(String, Integer)]])
          .returns(T::Boolean)
      }
      def keg_contain?(string, keg, ignores, runtime_names = nil,
                       binary_relocation_files: [], binary_relocation_diagnostics: [])
        @put_string_exists_header, @put_filenames = nil

        print_filename = lambda do |str, filename|
          unless @put_string_exists_header
            opoo "String '#{str}' still exists in these files:"
            @put_string_exists_header = T.let(true, T.nilable(T::Boolean))
          end

          @put_filenames ||= T.let([], T.nilable(T::Array[T.any(String, Pathname)]))

          return false if @put_filenames.include?(filename)

          puts Formatter.error(filename.to_s)
          @put_filenames << filename
        end

        result = T.let(false, T::Boolean)

        include_movabs = Hardware::CPU.intel? && string == HOMEBREW_PREFIX.to_s
        keg.each_unique_file_matching(string, include_movabs:) do |file|
          next if Metafiles::EXTENSIONS.include?(file.extname) # Skip document files.

          linked_libraries = Keg.file_linked_libraries(file, string)
          text_matches = Keg.text_matches_in_file(file, string, ignores, linked_libraries, runtime_names)
          next if linked_libraries.empty? && text_matches.empty?

          result = true
          if args.verbose?
            print_filename.call(string, file)
            linked_libraries.each { |lib| puts " #{Tty.bold}-->#{Tty.reset} links to #{lib}" }
          end

          next if text_matches.empty?

          if keg.binary_file?(file)
            relative_path = file.relative_path_from(keg.to_path)
            binary_relocation_files << relative_path unless binary_relocation_files.include?(relative_path)
            text_matches.each do |match, offset|
              break if binary_relocation_diagnostics.size >= MAXIMUM_STRING_MATCHES

              diagnostic = {
                "path"   => relative_path.to_s,
                "string" => binary_relocation_diagnostic_string(match, relative_path, offset),
                "offset" => offset.to_i(16),
              }
              binary_relocation_diagnostics << diagnostic unless binary_relocation_diagnostics.include?(diagnostic)
            end
          end

          next unless args.verbose?

          text_matches.first(MAXIMUM_STRING_MATCHES).each do |match, offset|
            puts " #{Tty.bold}-->#{Tty.reset} match '#{match}' at offset #{Tty.bold}0x#{offset}#{Tty.reset}"
          end

          next if text_matches.size <= MAXIMUM_STRING_MATCHES

          puts "Only the first #{MAXIMUM_STRING_MATCHES} matches were output."
        end

        keg_contain_absolute_symlink_starting_with?(string, keg) || result
      end

      sig { params(string: String, keg: Keg).returns(T::Boolean) }
      def keg_contain_absolute_symlink_starting_with?(string, keg)
        absolute_symlinks_start_with_string = []
        keg.find do |pn|
          next if !pn.symlink? || !(link = pn.readlink).absolute?

          absolute_symlinks_start_with_string << pn if link.to_s.start_with?(string)
        end

        if args.verbose? && absolute_symlinks_start_with_string.present?
          opoo "Absolute symlink starting with #{string}:"
          absolute_symlinks_start_with_string.each do |pn|
            puts "  #{pn} -> #{Utils::Path.resolved_path(pn)}"
          end
        end

        !absolute_symlinks_start_with_string.empty?
      end

      sig { params(cellar: T.nilable(T.any(String, Symbol))).returns(T::Boolean) }
      def cellar_parameter_needed?(cellar)
        default_cellars = [
          Homebrew::DEFAULT_MACOS_CELLAR,
          Homebrew::DEFAULT_MACOS_ARM_CELLAR,
          Homebrew::DEFAULT_LINUX_CELLAR,
        ]
        cellar.present? && default_cellars.exclude?(cellar)
      end

      sig { params(formula: Formula).returns(T::Array[Regexp]) }
      def formula_ignores(formula)
        # Ignore matches to go keg, because all go binaries are statically linked.
        any_go_deps = formula.deps.any? do |dep|
          Version.formula_optionally_versioned_regex(:go).match?(dep.name)
        end
        return [] unless any_go_deps

        cellar_regex = Regexp.escape(HOMEBREW_CELLAR.to_s)
        go_regex = Version.formula_optionally_versioned_regex(:go, full: false)
        Array(%r{#{cellar_regex}/#{go_regex}/[\d.]+/libexec})
      end
    end
  end
end
