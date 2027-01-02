# typed: strict
# frozen_string_literal: true

require "open3"
require "utils/output"
autoload :Sandbox, "sandbox"

class Keg
  extend Utils::Output::Mixin

  PREFIX_PLACEHOLDER = "@@HOMEBREW_PREFIX@@"
  CELLAR_PLACEHOLDER = "@@HOMEBREW_CELLAR@@"
  REPOSITORY_PLACEHOLDER = "@@HOMEBREW_REPOSITORY@@"
  LIBRARY_PLACEHOLDER = "@@HOMEBREW_LIBRARY@@"
  PERL_PLACEHOLDER = "@@HOMEBREW_PERL@@"
  JAVA_PLACEHOLDER = "@@HOMEBREW_JAVA@@"
  NULL_BYTE = "\x00"

  class Relocation
    # Free Pascal also embeds paths directly after -FD, -Fl, -Fr and -Fu.
    RELOCATABLE_PATH_REGEX_PREFIX = /(?:(?<=-F|-F[Dlru]|-I|-L|-isystem)|(?<![a-zA-Z0-9]))/

    sig { void }
    def initialize
      @replacement_map = T.let({}, T::Hash[Symbol, [T.any(String, Regexp), String]])
    end

    sig { returns(Relocation) }
    def freeze
      @replacement_map.freeze
      super
    end

    sig { params(key: Symbol, old_value: T.any(String, Regexp), new_value: String, path: T::Boolean).void }
    def add_replacement_pair(key, old_value, new_value, path: false)
      old_value = self.class.path_to_regex(old_value) if path
      @replacement_map[key] = [old_value, new_value]
    end

    sig { params(key: Symbol).returns([T.any(String, Regexp), String]) }
    def replacement_pair_for(key)
      @replacement_map.fetch(key)
    end

    sig { params(text: String).returns(T::Boolean) }
    def replace_text!(text)
      replacements = @replacement_map.values.to_h

      sorted_keys = replacements.keys.sort_by do |key|
        key.is_a?(String) ? key.length : 999
      end.reverse

      any_changed = T.let(nil, T.nilable(String))
      sorted_keys.each do |key|
        changed = text.gsub!(key, replacements.fetch(key))
        any_changed ||= changed
      end
      !any_changed.nil?
    end

    sig { params(path: T.any(String, Regexp)).returns(Regexp) }
    def self.path_to_regex(path)
      path = case path
      when String
        Regexp.escape(path)
      when Regexp
        path.source
      end
      Regexp.new(RELOCATABLE_PATH_REGEX_PREFIX.source + path)
    end
  end

  sig { void }
  def fix_dynamic_linkage
    relativize_prefix_symlinks!
  end

  sig { returns(T::Boolean) }
  def formula_preserve_rpath?
    installed_formula = Formulary.keg_formula_path(path, name)
    formula = installed_formula.file? ? Formulary.from_path(installed_formula) : Formula[name]
    formula.preserve_rpath?
  rescue FormulaUnavailableError
    false
  end

  # Relocation never rewrites symlink targets, so make absolute symlinks into
  # the given prefix or cellar relative to keep them resolving anywhere.
  sig { params(prefix: String, cellar: String).void }
  def relativize_prefix_symlinks!(prefix: HOMEBREW_PREFIX.to_s, cellar: HOMEBREW_CELLAR.to_s)
    symlink_files.each do |file|
      link = file.readlink
      # Don't fix relative symlinks
      next unless link.absolute?

      target = if link.to_s.start_with?("#{cellar}/")
        HOMEBREW_CELLAR/link.to_s.delete_prefix("#{cellar}/")
      elsif link.to_s.start_with?("#{prefix}/")
        HOMEBREW_PREFIX/link.to_s.delete_prefix("#{prefix}/")
      end
      next if target.nil?

      new_src = target.relative_path_from(file.parent)
      file.unlink
      FileUtils.ln_s(new_src, file)
    end
  end

  # Whether the keg has any absolute symlinks, the only ones
  # {#relativize_prefix_symlinks!} might rewrite.
  sig { returns(T::Boolean) }
  def absolute_symlinks?
    symlink_files.any? { |file| file.readlink.absolute? }
  end

  sig {
    params(_relocation: Relocation, with_placeholders: T::Boolean,
           files: T.nilable(T::Array[Pathname])).returns(T::Array[Pathname])
  }
  def relocate_dynamic_linkage(_relocation, with_placeholders: false, files: nil) = []

  sig { params(_options: T::Hash[Symbol, T::Boolean]).returns(T::Array[Symbol]) }
  def detect_cxx_stdlibs(_options = {})
    []
  end

  sig { params(_file: Pathname, _string: String).returns(T::Array[String]) }
  def self.file_linked_libraries(_file, _string)
    []
  end

  sig { returns(T::Array[String]) }
  def self.strings_encoding_args
    []
  end
end

require_relative "keg_relocate/placeholders"
require_relative "keg_relocate/build_prefix"
require_relative "keg_relocate/x86_64"
require_relative "keg_relocate/files"
require_relative "keg_relocate/text"
require_relative "keg_relocate/elf"

require "extend/os/keg_relocate"
