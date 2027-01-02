# typed: strict
# frozen_string_literal: true

class LinkageChecker
  sig { void }
  def display_normal_output
    display_items "System libraries", @system_dylibs
    display_items "Homebrew libraries", @brewed_dylibs
    display_items "Indirect dependencies with linkage", @indirect_deps
    display_items "@rpath-referenced libraries", @variable_dylibs
    display_items "Missing libraries", @broken_dylibs
    display_items "Broken dependencies", @broken_deps
    display_items "Undeclared dependencies with linkage", @undeclared_deps
    display_items "Dependencies with no linkage", @unnecessary_deps
    display_items "Homebrew dependencies not requiring linkage", @no_linkage_deps
    display_items "Unexpected linkage for no_linkage dependencies", @unexpected_linkage_deps
    display_items "Unwanted system libraries", @unwanted_system_dylibs
    display_items "Files with missing rpath", @files_missing_rpaths
    display_items "@executable_path references in libraries", @executable_path_dylibs
  end

  sig { void }
  def display_reverse_output
    return if @reverse_links.empty?

    sorted = @reverse_links.sort
    sorted.each do |dylib, files|
      puts dylib
      files.each do |f|
        unprefixed = f.to_s.delete_prefix "#{keg}/"
        puts "  #{unprefixed}"
      end
      puts if dylib != sorted.last&.first
    end
  end

  sig { params(puts_output: T::Boolean, strict: T::Boolean).returns(String) }
  def display_test_output(puts_output: true, strict: false)
    output = [
      display_items("Missing libraries", @broken_dylibs, puts_output:),
      display_items("Broken dependencies", @broken_deps, puts_output:),
      display_items("Unwanted system libraries", @unwanted_system_dylibs, puts_output:),
      display_items("Conflicting libraries", @version_conflict_deps, puts_output:),
      display_items("Indirect dependencies with linkage", @indirect_deps, puts_output:),
      display_items("Unexpected linkage for no_linkage dependencies", @unexpected_linkage_deps, puts_output:),
      display_items("Undeclared dependencies with linkage", @undeclared_deps, puts_output:),
    ]
    if strict
      output << display_items("Files with missing rpath", @files_missing_rpaths, puts_output:)
      output << display_items("@executable_path references in libraries", @executable_path_dylibs, puts_output:)
    end
    output.compact.join("\n")
  end

  private

  sig { params(arr: T::Array[String]).void }
  def sort_by_formula_full_name!(arr)
    arr.sort! do |a, b|
      if a.include?("/") && b.exclude?("/")
        1
      elsif a.exclude?("/") && b.include?("/")
        -1
      else
        (a <=> b).to_i
      end
    end
  end

  # Display a list of things.
  sig {
    params(
      label:       String,
      things:      T.any(T::Array[String], T::Set[String], T::Hash[String, T::Enumerable[String]]),
      puts_output: T::Boolean,
    ).returns(T.nilable(String))
  }
  def display_items(label, things, puts_output: true)
    return if things.empty?

    output = ["#{label}:"]
    if things.is_a? Hash
      things.sort.each do |list_label, items|
        items.sort.each do |item|
          output << "#{item} (#{list_label})"
        end
      end
    else
      output.concat(things.sort)
    end
    output = output.join("\n  ")
    puts output if puts_output
    output
  end
end
