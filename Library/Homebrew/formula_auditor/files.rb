# typed: strict
# frozen_string_literal: true

module Homebrew
  class FormulaAuditor
    sig { void }
    def audit_style
      return unless @style_offenses

      @style_offenses.each do |offense|
        problem offense.message, location: offense.location, corrected: offense.corrected?
      end
    end

    sig { void }
    def audit_file
      if formula.core_formula? && @versioned_formula
        unversioned_name = formula.name.gsub(/@.*$/, "")

        # ignore when an unversioned formula doesn't exist after an explicit rename
        return if formula.tap!.formula_renames.key?(unversioned_name)

        # build this ourselves as we want e.g. homebrew/core to be present
        full_name = "#{formula.tap!}/#{unversioned_name}"

        unversioned_formula = begin
          Formulary.factory(full_name).path
        rescue FormulaUnavailableError, TapFormulaAmbiguityError
          formula.path.dirname/"#{unversioned_name}#{formula.path.extname}"
        end
        unless unversioned_formula.exist?
          problem "#{formula} is versioned but no #{unversioned_name} formula exists"
        end
      elsif formula.stable? && !@versioned_formula
        versioned_formulae = formula.versioned_formulae - [formula]
        check_versioned_aliases(versioned_formulae) if versioned_formulae.present?
      end

      return unless formula.core_formula?

      expected_path = formula.tap!.new_formula_path(formula.name).sub_ext(formula.path.extname)
      return if formula.path == expected_path

      problem <<~EOS
        Formula is in wrong path:
          Expected: #{expected_path}
            Actual: #{formula.path}
      EOS
    end

    sig { returns(T::Array[String]) }
    def self.aliases
      # core aliases + tap alias names + tap alias full name
      @aliases ||= Formula.aliases + Formula.tap_aliases
    end

    sig { void }
    def audit_text
      return if formula.path.extname == ".jsonc"

      require "utils/ast"

      bin_names = [formula.name, *formula.aliases].to_set
      [formula.bin, formula.sbin].each do |dir|
        bin_names.merge(dir.children.map { |child| child.basename.to_s }) if dir.directory?
      end
      Utils::AST::FormulaAST.new(Formulary.formula_contents(formula.path)).test_commands.each do |cmd, name|
        next unless bin_names.include?(name)

        problem %Q(Fully scope test `#{cmd}` calls, e.g.: #{cmd} "\#{bin}/#{name}")
      end
    end

    sig { void }
    def audit_prefix_has_contents
      return unless formula.prefix.directory?
      return unless Keg.new(formula.prefix).empty_installation?

      problem <<~EOS
        The installation seems to be empty. Please ensure the prefix
        is set correctly and expected files are installed.
        The prefix configure/make argument may be case-sensitive.
      EOS
    end

    private

    sig { params(versioned_formulae: T::Array[Formula]).void }
    def check_versioned_aliases(versioned_formulae)
      versioned_aliases, unversioned_aliases = formula.aliases.partition { |a| /.@\d/.match?(a) }
      last_alias_version = versioned_formulae.fetch(-1).name.split("@").fetch(-1)

      major = formula.version.major
      major_minor = formula.version.major_minor
      valid_main_alias_names = ["#{formula.name}@#{major}", "#{formula.name}@#{major_minor}"].uniq
      alias_name = if last_alias_version.split(".").length == 1
        valid_main_alias_names.fetch(0)
      else
        valid_main_alias_names.fetch(-1)
      end

      # Also accept versioned aliases with names of other aliases, but do not require them.
      valid_other_alias_names = unversioned_aliases.flat_map do |name|
        ["#{name}@#{major}", "#{name}@#{major_minor}"]
      end

      unless @core_tap
        [versioned_aliases, valid_main_alias_names, valid_other_alias_names].each do |array|
          array.map! { |a| "#{formula.tap}/#{a}" }
        end
      end

      valid_versioned_aliases = versioned_aliases & valid_main_alias_names
      invalid_versioned_aliases = versioned_aliases - valid_main_alias_names - valid_other_alias_names

      latest_versioned_formula = versioned_formulae.fetch(0).name

      if valid_versioned_aliases.empty? && alias_name != latest_versioned_formula
        if formula.tap
          relative_path = formula.path.to_s.gsub(formula.tap!.path.to_s, "..")
          problem <<~EOS
            Formula has other versions so create a versioned alias:
              cd #{formula.tap!.alias_dir}
              ln -s #{relative_path} #{alias_name}
          EOS
        else
          problem "Formula has other versions so create an alias named '#{alias_name}'."
        end
      end

      return if invalid_versioned_aliases.blank?

      problem <<~EOS
        Formula has invalid versioned aliases:
          #{invalid_versioned_aliases.join("\n  ")}
      EOS
    end
  end
end
