# typed: strict
# frozen_string_literal: true

class Keg
  sig {
    params(relocation: Relocation, files: T.nilable(T::Array[Pathname]), bottling: T::Boolean).returns(T::Array[Pathname])
  }
  def replace_text_in_files(relocation, files: nil, bottling: false)
    files ||= text_files | libtool_files

    changed_files = T.let([], T::Array[Pathname])
    keg_files(files).group_by { |f| f.stat.ino }.each_value do |hardlinks|
      first = hardlinks.fetch(0)
      rest = hardlinks.drop(1)
      s = first.open("rb", &:read)
      # Older bottles still need their placeholders restored on pour.
      next if bottling && signed_phar?(s)

      # Use full prefix replacement for Homebrew-created files when using selective relocation
      file_relocation = if bottling && new_usr_local_relocation? && homebrew_created_file?(first)
        prepare_relocation_to_placeholders(new_usr_local_relocation: false)
      else
        relocation
      end
      next unless file_relocation.replace_text!(s)

      changed_files += hardlinks.map { |file| file.relative_path_from(path) }

      begin
        first.atomic_write(s)
      rescue SystemCallError
        Utils::Path.ensure_writable(first) do
          first.open("wb") { |f| f.write(s) }
        end
      else
        rest.each { |file| FileUtils.ln(first, file, force: true) }
      end
    end
    changed_files
  end

  sig { returns(T::Array[Pathname]) }
  def text_files
    text_files = []
    return text_files if !which("file") || !which("xargs")

    files = Set.new path.find.reject { |pn|
      next true if pn.symlink?
      next true if pn.directory?
      next false if pn.basename.to_s == "orig-prefix.txt" # for python virtualenvs
      next true if pn.dirname == self/".brew" && pn.stem == name && %w[.rb .json .jsonc].include?(pn.extname)

      require "metafiles"
      next true if Metafiles::EXTENSIONS.include?(pn.extname)

      if Utils::Path.text_executable?(pn)
        text_files << pn
        next true
      end
      false
    }
    output, _status = Open3.capture2("xargs -0 file --no-dereference --print0",
                                     stdin_data: files.to_a.join("\0"))
    # `file` output sometimes contains data from the file, which may include
    # invalid UTF-8 entities, so tell Ruby this is just a bytestring
    output.force_encoding(Encoding::ASCII_8BIT)
    output.each_line do |line|
      path, info = line.split("\0", 2)
      # `file` sometimes prints more than one line of output per file;
      # subsequent lines do not contain a null-byte separator, so `info`
      # will be `nil` for those lines
      next unless info
      next unless info.include?("text")

      path = Pathname.new(path)
      next unless files.include?(path)

      text_files << path
    end

    text_files
  end

  # Match the assignment on each line only when its value starts with the complete prefix.
  sig { params(prefix: String).returns(Regexp) }
  def self.prefix_assignment_regex(prefix)
    variable = /[a-zA-Z_]\w*/
    # CLISP marks embedded library and locale directory assignments with %MAGIC%.
    %r{^[ \t]*(?:set[ \t]+#{variable}[ \t]+|(?:%MAGIC%)?#{variable}=)(?=#{Regexp.escape(prefix)}(?:[/:]|\r?$))}
  end

  sig {
    params(file: Pathname, string: String, ignores: T::Array[Regexp], linked_libraries: T::Array[String],
           formula_and_runtime_deps_names: T.nilable(T::Array[String])).returns(T::Array[[String, String]])
  }
  def self.text_matches_in_file(file, string, ignores, linked_libraries, formula_and_runtime_deps_names)
    text_matches = []
    path_regex = Relocation.path_to_regex(string)
    assignment = prefix_assignment_regex(string)
    runtime_path = %r{\A(?:file://)?#{Regexp.escape(string)}/(?:etc/(?:sgml|xml)/catalog|var/[^\s:;]+)\z}
    each_candidate_string(file, string) do |(offset, match)|
      next if ignores.any? { |i| match.match?(i) }
      next unless match.match? path_regex

      # Lua separates module search templates with semicolons, e.g. `./?.lua;/opt/homebrew/share/luajit-2.1/?.lua`.
      match.sub(assignment, "").split(/[:;]/).each do |item|
        # A high byte just before a path can be reported as part of the same run.
        sub_match = item.b.sub(%r{\A[\x80-\xFF]+(?=/)}n, "")
        next unless sub_match.match? path_regex
        next if linked_libraries.include? sub_match # Don't bother reporting a string if it was found by otool

        # Lua's versioned search directories may only be created when the first module is installed.
        sub_match.sub!(%r{/lua(?:/|jit-)\d+\.\d+/\?(?:\.lua|/init\.lua|\.so)\z}, "")

        next if ignore_text_path?(sub_match, string, match, assignment, runtime_path, formula_and_runtime_deps_names:)

        text_matches << [match, offset] unless text_matches.any? { |text| text.last == offset }
      end
    end
    text_matches
  end

  sig {
    params(sub_match: String, string: String, match: String, assignment: Regexp, runtime_path: Regexp,
           formula_and_runtime_deps_names: T.nilable(T::Array[String]))
      .returns(T::Boolean)
  }
  private_class_method def self.ignore_text_path?(sub_match, string, match, assignment, runtime_path,
                                                  formula_and_runtime_deps_names:)
    # Programs can search the brewed terminfo database without depending on ncurses.
    optional_terminfo = sub_match == "#{string}/opt/ncurses/share/terminfo"
    if !File.exist?(sub_match)
      # Vendor directories, catalogues, databases and sockets may only be created after the pour.
      vendor_path = match.match?(assignment) && must_be_writable_directories.include?(Pathname.new(sub_match))
      return true if !optional_terminfo && !vendor_path && !match.match?(runtime_path)
    elsif !optional_terminfo && formula_and_runtime_deps_names.present?
      # Do not report matches to build dependencies.
      begin
        keg_name = Keg.for(Pathname.new(sub_match)).name
        return true unless formula_and_runtime_deps_names.include? keg_name
      rescue NotAKegError
        nil
      end
    end
    false
  end
end
