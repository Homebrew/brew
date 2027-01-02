# typed: strict
# frozen_string_literal: true

class Reporter
  sig { params(force: T::Boolean, verbose: T::Boolean).void }
  def migrate_formula_rename(force:, verbose:)
    Formula.installed.each do |formula|
      next unless Migrator.needs_migration?(formula)

      oldnames_to_migrate = formula.oldnames.select do |oldname|
        oldname_rack = HOMEBREW_CELLAR/oldname
        next false unless oldname_rack.exist?

        if oldname_rack.subdirs.empty?
          Utils::Path.rmdir_if_possible(oldname_rack)
          next false
        end

        true
      end
      next if oldnames_to_migrate.empty?

      Migrator.migrate_if_needed(formula, force:)
    end
  end

  sig { params(name: String, new_name: String, new_tap: Tap).returns(T::Boolean) }
  def ensure_trusted_tap_installed!(name, new_name, new_tap)
    return true if new_tap.installed?

    unless Homebrew::Trust.trusted_tap?(new_tap)
      new_bare_name = Utils.name_from_full_name(new_name)
      new_full_name = "#{new_tap.name}/#{new_bare_name}"
      # `brew migrate` only migrates renamed packages, so a tap-only migration
      # (unchanged name) needs a reinstall from the new tap instead.
      complete_command = if new_bare_name == name
        "brew reinstall #{name}"
      else
        "brew migrate #{name}"
      end
      opoo <<~EOS
        Not automatically tapping #{new_tap} to migrate #{name} as it is not a
        trusted tap. To complete the migration yourself, run:
          brew tap #{new_tap}
          brew trust #{new_full_name}
          #{complete_command}
      EOS
      return false
    end

    new_tap.ensure_installed!
    true
  end

  sig { params(type: Symbol, full_name: String, reinstall: T::Boolean).returns(T::Boolean) }
  def ensure_trusted_migration_target!(type, full_name, reinstall: false)
    return true if Homebrew::Trust.trusted?(type, full_name)

    command = reinstall ? "reinstall" : "install"
    opoo <<~EOS
      Not automatically installing #{full_name} because the migration target is
      not trusted.
      To complete the migration yourself, run:
        brew trust --#{type} #{full_name}
        brew #{command} --#{type} #{full_name}
    EOS
    false
  end

  sig { returns(String) }
  def diff
    @diff ||= T.let(nil, T.nilable(String))
    @diff ||= if installed_from_api?
      api_diff
    else
      Utils.popen_read(
        "git", "-C", tap.path, "diff-tree", "-r", "--name-status", "--diff-filter=AMDR",
        "-M85%", "--end-of-options", initial_revision, current_revision
      )
    end
  end

  private

  sig { returns(String) }
  def api_diff
    # Hack `git diff` output with regexes to look like `git diff-tree` output.
    # This saves duplicating the #report logic.
    diff_output = Utils.popen_read("git", "diff", "--no-ext-diff", api_names_before_txt, api_names_txt)
    header_regex = /^(---|\+\+\+) /
    add_delete_characters = ["+", "-"].freeze

    api_dir_prefix = self.api_dir_prefix
    raise ArgumentError, "#{tap} needs an API directory prefix to diff" if api_dir_prefix.nil?

    api_dir_prefix_basename = api_dir_prefix.basename

    diff_hash = diff_output.lines.each_with_object({}) do |line, hash|
      next if line.match?(header_regex)
      next unless add_delete_characters.include?(line[0])

      name = line.chomp.delete_prefix("+").delete_prefix("-")
      file = "#{api_dir_prefix_basename}/#{name}.rb"

      hash[file] ||= 0
      if line.start_with?("+")
        hash[file] += 1
      elsif line.start_with?("-")
        hash[file] -= 1
      end
    end

    diff_hash.filter_map do |file, count|
      if count.positive?
        "A #{file}"
      elsif count.negative?
        "D #{file}"
      end
    end.join("\n")
  end
end
