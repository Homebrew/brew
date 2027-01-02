# typed: strict
# frozen_string_literal: true

require "system_command"
require "utils/shell"

require "utils/service"

# A formula's caveats.
class Caveats
  extend Forwardable

  sig { returns(Formula) }
  attr_reader :formula

  sig { params(formula: Formula, shadowed_path: T::Boolean).void }
  def initialize(formula, shadowed_path: true)
    @formula = formula
    @shadowed_path = shadowed_path
    @caveats = T.let(nil, T.nilable(String))
    @completions_and_elisp = T.let(nil, T.nilable(T::Array[String]))
    @shadowed_executables = T.let(nil, T.nilable(T::Array[[String, Pathname]]))
  end

  sig { returns(String) }
  def caveats
    @caveats ||= begin
      caveats = []
      build = formula.build
      begin
        formula.build = Tab.for_formula(formula)
        string = formula.caveats.to_s
        caveats << "#{string.chomp}\n" unless string.empty?
      ensure
        formula.build = build
      end
      caveats << keg_only_text
      caveats << shadowed_path_text if @shadowed_path
      caveats << service_caveats
      caveats.compact.join("\n")
    end
  end

  sig { returns(T::Boolean) }
  def empty?
    caveats.blank? && completions_and_elisp.blank?
  end

  delegate [:to_s] => :caveats

  sig { returns(T::Array[String]) }
  def completions_and_elisp
    @completions_and_elisp ||= begin
      valid_shells = [:bash, :zsh, :fish, :pwsh].freeze
      current_shell = Utils::Shell.preferred || Utils::Shell.parent
      shells = if current_shell.present? &&
                  (shell_sym = current_shell.to_sym) &&
                  valid_shells.include?(shell_sym)
        [shell_sym]
      else
        valid_shells
      end
      completions_and_elisp = shells.map do |shell|
        function_completion_caveats(shell)
      end
      completions_and_elisp << elisp_caveats
      completions_and_elisp.compact
    end
  end

  sig { params(skip_reason: T::Boolean).returns(T.nilable(String)) }
  def keg_only_text(skip_reason: false)
    return unless formula.keg_only?
    return if formula.linked?

    s = if skip_reason
      ""
    else
      <<~EOS
        #{formula.name} is keg-only because #{formula.keg_only_reason.to_s.chomp}.
        It is not symlinked into #{HOMEBREW_PREFIX} by default.
      EOS
    end.dup

    has_bin = formula.bin.directory?
    has_sbin = formula.sbin.directory?
    if has_bin || has_sbin
      s << <<~EOS

        To put #{formula.name} first in your PATH, run:
      EOS
      s << "  #{Utils::Shell.prepend_path_in_profile(formula.opt_bin.to_s)}\n" if has_bin
      s << "  #{Utils::Shell.prepend_path_in_profile(formula.opt_sbin.to_s)}\n" if has_sbin
    end

    has_lib = formula.lib.directory?
    has_include = formula.include.directory?
    if has_lib || has_include
      s << <<~EOS

        If compilers cannot find #{formula.name}, set:
      EOS

      s << "  #{Utils::Shell.export_value("LDFLAGS", "-L#{formula.opt_lib}")}\n" if has_lib

      s << "  #{Utils::Shell.export_value("CPPFLAGS", "-I#{formula.opt_include}")}\n" if has_include

      append_build_tool_caveats(s)
    end
    s << "\n" unless s.end_with?("\n")
    s
  end

  sig { returns(T::Array[[String, Pathname]]) }
  def shadowed_path_executables
    return [] if Homebrew::EnvConfig.no_path_shadow_check?
    return [] unless formula.any_version_installed?

    shadowed = shadowed_executables
    shadowed = shadowed.select { |_, shadower| sibling_keg_name(shadower) } if formula.keg_only? && !formula.linked?
    shadowed.sort_by(&:first)
  end

  sig { returns(T.nilable(String)) }
  def shadowed_path_text
    shadowed = shadowed_path_executables
    return if shadowed.empty?

    sibling, external = shadowed.partition { |_, shadower| sibling_keg_name(shadower) }
    blocks = []

    blocks << "#{shadowed_columns(external)}\n" if external.any?

    if sibling.any?
      blocks << <<~EOS
        #{shadowed_columns(sibling)}
        Run `brew link #{formula.name}` to switch to this version.
      EOS
    end

    s = blocks.join("\n").dup
    unless Homebrew::EnvConfig.no_env_hints?
      s << "To skip this PATH check, set `HOMEBREW_NO_PATH_SHADOW_CHECK=1`.\n"
      s << "Hide these hints with `HOMEBREW_NO_ENV_HINTS=1` (see `man brew`).\n"
    end
    s
  end

  # A warning that a linked sibling formula's commands are invoked by name
  # instead of this pinned formula's.
  sig { returns(T.nilable(String)) }
  def pinned_sibling_text
    siblings = shadowed_path_executables.filter_map { |_, path| path if sibling_keg_name(path) }
    shadower = siblings.find { |path| Keg.for(path).linked? }
    return unless shadower

    keg = Keg.for(shadower)
    name = formula.full_name
    advice = ["remove the pin, run:\n  brew unpin #{name}"]
    # `brew link` does not change commands found in a sibling's `opt` directory
    # and refuses formulae that are keg-only for another reason without `--force`.
    if siblings.all? { |path| [HOMEBREW_PREFIX/"bin", HOMEBREW_PREFIX/"sbin"].include?(path.dirname) } &&
       (!formula.keg_only? || formula.keg_only_reason&.versioned_formula?)
      advice << "switch to #{name}, run:\n  brew link #{name}"
      # `brew doctor` asks for unlinked formulae to be linked unless they are keg-only.
      advice.reverse! unless formula.keg_only?
    end
    <<~EOS
      #{name} is pinned, but #{keg.name} (#{keg.version}) is the linked version.
      To #{advice.join("\nOr to ")}
    EOS
  end

  private

  sig { params(text: String).void }
  def append_build_tool_caveats(text)
    if which("pkgconf", ORIGINAL_PATHS) &&
       ((formula.lib/"pkgconfig").directory? || (formula.share/"pkgconfig").directory?)
      text << <<~EOS

        If `pkgconf` cannot find #{formula.name}, set:
      EOS

      if (formula.lib/"pkgconfig").directory?
        text << "  #{Utils::Shell.export_value("PKG_CONFIG_PATH", "#{formula.opt_lib}/pkgconfig")}\n"
      end

      if (formula.share/"pkgconfig").directory?
        text << "  #{Utils::Shell.export_value("PKG_CONFIG_PATH", "#{formula.opt_share}/pkgconfig")}\n"
      end
    end

    if which("cmake", ORIGINAL_PATHS) &&
       ((formula.lib/"cmake").directory? || (formula.share/"cmake").directory?)
      cmake_path = Utils::Shell.export_value("CMAKE_PREFIX_PATH", formula.opt_prefix.to_s)
      text << <<~EOS

        If `cmake` cannot find #{formula.name}, set:
          #{cmake_path}
      EOS
    end
  end

  sig { params(shadowed: T::Array[[String, Pathname]]).returns(String) }
  def shadowed_columns(shadowed)
    shadowed.group_by { |_, shadower| [shadower.dirname, sibling_keg_name(shadower)] }
            .map do |(dir, sibling), executables|
      names = executables.map { |name, _| name }
      linked_sibling = sibling ? "linked #{sibling} " : ""
      columns = Formatter.columns(names, min_width: names.map(&:length).max.to_i)
      "Your shell uses these #{linked_sibling}commands from #{dir} instead of #{formula.name}'s:\n#{columns}"
    end.join
       .chomp
  end

  sig { params(shadower: Pathname).returns(T.nilable(String)) }
  def sibling_keg_name(shadower)
    target = shadower.realpath
    return unless target.to_s.start_with?("#{HOMEBREW_CELLAR.realpath}/")

    name = target.relative_path_from(HOMEBREW_CELLAR.realpath).each_filename.first
    return if name.nil? || name == formula.name

    family = [
      formula.unversioned_formula_name,
      formula.name,
      *formula.versioned_formulae_names,
    ].compact
    name if family.include?(name)
  rescue Errno::ENOENT
    nil
  end

  sig { returns(T::Array[[String, Pathname]]) }
  def shadowed_executables
    @shadowed_executables ||= [formula.opt_bin, formula.opt_sbin].flat_map do |dir|
      next [] unless dir.directory?

      dir.children.filter_map do |child|
        next if !child.file? || !child.executable?

        name = child.basename.to_s
        found = which(name, ORIGINAL_PATHS)
        next unless found
        next if found.realpath == child.realpath

        [name, found]
      rescue Errno::ENOENT
        nil
      end
    end
  end

  sig { returns(T.nilable(Keg)) }
  def keg
    return @keg if @keg

    keg = [formula.prefix, formula.opt_prefix, formula.linked_keg].filter_map do |d|
      Keg.new(Utils::Path.resolved_path(d))
    rescue
      nil
    end.first
    @keg = T.let(keg, T.nilable(Keg))
    keg
  end

  sig { params(shell: Symbol).returns(T.nilable(String)) }
  def function_completion_caveats(shell)
    return unless (keg = self.keg)
    return unless which(shell.to_s, ORIGINAL_PATHS)

    completion_installed = keg.completion_installed?(shell)
    functions_installed = keg.functions_installed?(shell)
    return if !completion_installed && !functions_installed

    installed = []
    installed << "completions" if completion_installed
    installed << "functions" if functions_installed

    root_dir = formula.keg_only? ? formula.opt_prefix : HOMEBREW_PREFIX

    case shell
    when :bash
      <<~EOS
        Bash completion has been installed to:
          #{root_dir}/etc/bash_completion.d
      EOS
    when :fish
      fish_caveats = "fish #{installed.join(" and ")} have been installed to:"
      fish_caveats << "\n  #{root_dir}/share/fish/vendor_completions.d" if completion_installed
      fish_caveats << "\n  #{root_dir}/share/fish/vendor_functions.d" if functions_installed
      fish_caveats.freeze
    when :zsh
      <<~EOS
        zsh #{installed.join(" and ")} have been installed to:
          #{root_dir}/share/zsh/site-functions
      EOS
    when :pwsh
      <<~EOS
        PowerShell completion has been installed to:
          #{root_dir}/share/pwsh/completions
      EOS
    end
  end

  sig { returns(T.nilable(String)) }
  def elisp_caveats
    return if formula.keg_only?
    return unless (keg = self.keg)
    return unless keg.elisp_installed?

    <<~EOS
      Emacs Lisp files have been installed to:
        #{HOMEBREW_PREFIX}/share/emacs/site-lisp/#{formula.name}
    EOS
  end

  sig { returns(T.nilable(String)) }
  def service_caveats
    if formula.service?
      return if !formula.service.command? && !Utils::Service.installed?(formula)
    elsif !Utils::Service.installed?(formula) && !keg&.plist_installed?
      return
    end

    s = []

    # Brew services only works with these two tools
    return <<~EOS if !Utils::Service.systemctl? && !Utils::Service.launchctl? && formula.service.command?
      #{Formatter.warning("Warning:")} Could not find `launchctl` or `systemctl`.
      To start #{formula.name} manually, run:
        #{formula.service.manual_command}
    EOS

    startup = formula.service.requires_root?
    append_service_start_instructions(s, startup:)

    if formula.service.command?
      s << "To start #{formula.full_name} without a background service, run:"
      s << "  #{formula.service.manual_command}"
    end

    # pbpaste is the system clipboard tool on macOS and fails with `tmux` by default
    # check if this is being run under `tmux` to avoid failing
    if ENV.fetch("HOMEBREW_TMUX",
                 false) && File.executable?("/usr/bin/pbpaste") && !SystemCommand.quiet_system("/usr/bin/pbpaste")
      s << "" << "Warning: `brew services` does not work under `tmux`. Run it outside this session."
    end

    "#{s.join("\n")}\n"
  end

  sig { params(lines: T::Array[String], startup: T::Boolean).void }
  def append_service_start_instructions(lines, startup:)
    if Utils::Service.running?(formula)
      lines << "To restart #{formula.full_name} after an upgrade:"
      sudo = startup ? "sudo " : ""
      lines << "  #{sudo}brew services restart #{formula.full_name}"
    elsif startup
      lines << "To start #{formula.full_name} now and restart at startup:"
      lines << "  sudo brew services start #{formula.full_name}"
    else
      lines << "To start #{formula.full_name} now and restart at login:"
      lines << "  brew services start #{formula.full_name}"
    end
  end
end
