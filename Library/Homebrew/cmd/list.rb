# typed: strict
# frozen_string_literal: true

require "abstract_command"
require "metafiles"
require "formula"
require "cli/parser"
require "cask/list"
require "system_command"
require "tab"

module Homebrew
  module Cmd
    class List < AbstractCommand
      include SystemCommand::Mixin

      cmd_args do
        description <<~EOS
          List all installed formulae and casks.
          If <formula> is provided, summarise the paths within its current keg.
          If <cask> is provided, list its artifacts.
        EOS
        switch "--formula", "--formulae",
               description: "List only formulae, or treat all named arguments as formulae."
        switch "--cask", "--casks",
               description: "List only casks, or treat all named arguments as casks."
        switch "--full-name",
               description: "Print formulae with fully-qualified names. Unless `--full-name`, `--versions` " \
                            "or `--pinned` are passed, other options (i.e. `-1`, `-l`, `-r` and `-t`) are " \
                            "passed to `ls`(1) which produces the actual output."
        switch "--versions",
               description: "Show installed versions. Supply formula names, or cask names with `--cask`, " \
                            "to limit the list."
        switch "--json",
               description: "Output installed formulae and casks with versions, linked and opt-linked formula " \
                            "versions and pinned versions as JSON using the fast Bash command path. Requires " \
                            "`--versions`, no named arguments and `jq`."
        switch "--multiple",
               description: "Only show formulae with multiple versions installed. Implies `--versions`."
        switch "--pinned",
               description: "List only pinned packages, or only the specified (pinned) packages if <formula> or " \
                            "<cask> are provided. See also `pin`, `unpin`."
        switch "--installed-on-request",
               description: "List the formulae installed on request."
        switch "--no-installed-on-request",
               description: "List the formulae not installed on request (i.e. installed as dependencies)."
        switch "--installed-as-dependency",
               description: "List the formulae installed as dependencies.",
               odisabled:   true,
               replacement: "--no-installed-on-request"
        switch "--poured-from-bottle",
               description: "List the formulae installed from a bottle."
        switch "--built-from-source",
               description: "List the formulae compiled from source."

        # passed through to ls
        switch "-1",
               description: "Force output to be one entry per line. " \
                            "This is the default when output is not to a terminal."
        switch "-l",
               description: "List formulae and/or casks in long format. " \
                            "Has no effect when a formula or cask name is passed as an argument."
        switch "-r",
               description: "Reverse the order of formula and/or cask sorting to list the oldest entries first. " \
                            "Has no effect when a formula or cask name is passed as an argument."
        switch "-t",
               description: "Sort formulae and/or casks by time modified, listing most recently modified first. " \
                            "Has no effect when a formula or cask name is passed as an argument."

        conflicts "--formula", "--cask"
        conflicts "--multiple", "--cask"
        conflicts "--pinned", "--multiple"
        ["--installed-on-request", "--no-installed-on-request", "--installed-as-dependency",
         "--poured-from-bottle", "--built-from-source"].each do |flag|
          conflicts "--cask", flag
          conflicts "--versions", flag
          conflicts "--multiple", flag
          conflicts "--pinned", flag
          conflicts "-l", flag
        end
        ["-1", "-l", "-r", "-t"].each do |flag|
          conflicts "--versions", flag
          conflicts "--multiple", flag
          conflicts "--pinned", flag
        end
        ["--versions", "--multiple", "--pinned", "-l", "-r", "-t"].each do |flag|
          conflicts "--full-name", flag
        end

        named_args [:installed_formula, :installed_cask]
      end

      sig { override.void }
      def run
        args = self.args
        reject_json_output if args.json?

        one_per_line = args.public_send(:"1?")
        filter_flags = {
          "`--installed-on-request`"    => args.installed_on_request?,
          "`--no-installed-on-request`" => args.no_installed_on_request?,
          "`--poured-from-bottle`"      => args.poured_from_bottle?,
          "`--built-from-source`"       => args.built_from_source?,
        }.select { |_, enabled| enabled }.keys

        if args.pinned?
          list_pinned
        elsif filter_flags.any?
          list_filtered_formulae(filter_flags)
        elsif args.full_name? || args.versions? || args.multiple?
          list_formulae unless args.cask?
          list_casks if args.cask? || (!args.formula? && args.no_named? && !args.multiple?)
        elsif args.no_named?
          list_installation_directories(one_per_line:)
        else
          list_package_files(one_per_line:)
        end
      end

      sig { void }
      def list_pinned
        pinned = if args.no_named?
          entries = T.let([], T::Array[String])
          unless args.cask?
            Formula.racks.each do |rack|
              entry = pinned_formula_entry(rack.basename.to_s)
              entries << entry if entry
            end
          end

          if !args.formula? && Cask::Caskroom.path.directory?
            Cask::Caskroom.path.children.reject(&:file?).each do |path|
              entry = pinned_cask_entry(path.basename.to_s)
              entries << entry if entry
            end
          end
          entries
        else
          args.named.filter_map { |name| named_pinned_entry(name) }
        end

        puts pinned.sort(&Cask::List::TAP_AND_NAME_COMPARISON)
      end

      private

      sig { void }
      def reject_json_output
        raise UsageError, "`brew list --json` requires `--versions`." unless args.versions?
        raise UsageError, "`brew list --versions --json` does not support named arguments." unless args.no_named?

        raise UsageError, "`brew list --versions --json` is only supported by the fast Bash path with `jq`."
      end

      sig { params(name: String).returns(T.nilable(String)) }
      def named_pinned_entry(name)
        entry = T.let(nil, T.nilable(String))
        package_name = T.let(nil, T.nilable(String))

        unless args.cask?
          rack = Formulary.to_rack(name)
          if rack.exist?
            package_name = rack.basename.to_s
            entry ||= pinned_formula_entry(package_name)
          end
        end

        unless args.formula?
          token = ::Utils.name_from_full_name(name).to_s
          caskroom_path = Cask::Caskroom.path/token
          if caskroom_path.exist? || caskroom_path.symlink?
            package_name ||= token
            entry ||= pinned_cask_entry(token)
          end
        end

        if package_name
          opoo "#{package_name} not pinned" unless entry
        else
          Homebrew.failed = true
        end
        entry
      end

      sig { params(one_per_line: T::Boolean).void }
      def list_package_files(one_per_line:)
        kegs, casks = args.named.to_kegs_to_casks

        if args.verbose? || !$stdout.tty?
          find_args = %w[-not -type d -not -name .DS_Store -print]
          system_command! "find", args: kegs.map(&:to_s) + find_args, print_stdout: true if kegs.present?
          casks.each { |cask| raise Cask::CaskNotInstalledError, cask unless cask.installed? }
          system_command! "find", args: casks.map(&:caskroom_path) + find_args, print_stdout: true if casks.present?
        else
          kegs.each { |keg| PrettyListing.new keg }
          Cask::List.list_casks(*casks, one: one_per_line) if casks.present?
        end
      end

      sig { params(one_per_line: T::Boolean).void }
      def list_installation_directories(one_per_line:)
        ENV["CLICOLOR"] = nil

        ls_args = []
        ls_args << "-1" if one_per_line
        ls_args << "-l" if args.l?
        ls_args << "-r" if args.r?
        ls_args << "-t" if args.t?

        show_headings = $stdout.tty? && !args.formula? && !args.cask?
        if !args.cask? && HOMEBREW_CELLAR.exist? && HOMEBREW_CELLAR.children.any?
          ohai "Formulae" if show_headings
          system_command! "ls", args: [*ls_args, HOMEBREW_CELLAR], print_stdout: true
          puts if show_headings
        end
        return if args.formula?

        if Cask::Caskroom.any_casks_installed?
          ohai "Casks" if show_headings
          system_command! "ls", args: [*ls_args, Cask::Caskroom.path], print_stdout: true
        end

        # A broken symlink in the Caskroom (e.g. a dangling cask rename alias) lists
        # like an installed cask but cannot load or uninstall, so flag it.
        # Keep in sync with the broken-symlink warning in `homebrew-list` in
        # Library/Homebrew/list.sh.
        warn_about_broken_symlinks
      end

      sig { void }
      def warn_about_broken_symlinks
        broken_symlinks = Cask::Caskroom.path.glob("*").select { |child| child.symlink? && !child.exist? }
        return if broken_symlinks.empty?

        symlinks = broken_symlinks.map(&:basename).sort.join(", ")
        opoo "Broken Caskroom symlinks (`brew cleanup` removes them): #{symlinks}"
      end

      sig { params(name: String).returns(T.nilable(String)) }
      def pinned_formula_entry(name)
        pin_path = HOMEBREW_PINNED_KEGS/name
        return unless pin_path.symlink?

        return name unless args.versions?

        "#{name} #{pin_path.readlink.basename}"
      end

      sig { params(token: String).returns(T.nilable(String)) }
      def pinned_cask_entry(token)
        pin_path = HOMEBREW_PINNED_CASKS/token
        return if !pin_path.symlink? || !pin_path.exist?

        return token unless args.versions?

        target = Utils::Path.resolved_path(pin_path)
        "#{token} #{target.basename}"
      end

      sig { params(names: T::Array[String]).void }
      def print_full_names(names)
        return if names.empty?

        names.sort!(&Cask::List::TAP_AND_NAME_COMPARISON)
        puts(args.public_send(:"1?") ? names : Formatter.columns(names))
      end

      sig { params(filter_flags: T::Array[String]).void }
      def list_filtered_formulae(filter_flags)
        raise UsageError, "Cannot use #{filter_flags.join(", ")} with formula arguments." unless args.no_named?

        formulae = if args.t?
          Formula.installed.sort_by { |formula| formula.rack.mtime }.reverse!
        elsif args.full_name?
          Formula.installed.sort { |a, b| Cask::List::TAP_AND_NAME_COMPARISON.call(a.full_name, b.full_name) }
        else
          Formula.installed.sort
        end
        formulae.reverse! if args.r?
        formulae.each do |formula|
          statuses = matching_statuses(formula)
          next if statuses.empty?

          name = args.full_name? ? formula.full_name : formula.name
          if filter_flags.count > 1
            puts "#{name}: #{statuses.join(", ")}"
          else
            puts name
          end
        end
      end

      sig { params(formula: Formula).returns(T::Array[String]) }
      def matching_statuses(formula)
        tab = Tab.for_formula(formula)

        statuses = []
        statuses << "installed on request" if args.installed_on_request? && tab.installed_on_request
        statuses << "installed as dependency" if args.no_installed_on_request? && !tab.installed_on_request
        statuses << "poured from bottle" if args.poured_from_bottle? && tab.poured_from_bottle
        statuses << "built from source" if args.built_from_source? && !tab.poured_from_bottle
        statuses
      end

      sig { void }
      def list_formulae
        if args.full_name?
          names = if args.no_named?
            Formula.racks.map do |rack|
              installed_formula_full_name(rack)
            end
          else
            args.named.to_resolved_formulae.map(&:full_name)
          end
          print_full_names(names)
        else
          # Keep in sync with `homebrew-list-formula-versions` in Library/Homebrew/list.sh.
          names = formula_racks
          names.sort.each do |d|
            versions = d.subdirs.map { |pn| pn.basename.to_s }
            next if args.multiple? && versions.length < 2

            puts "#{d.basename} #{versions.join(" ")}"
          end
        end
      end

      sig { returns(T::Array[Pathname]) }
      def formula_racks
        if args.no_named?
          Formula.racks
        else
          racks = args.named.map { |n| Formulary.to_rack(n) }
          racks.select do |rack|
            Homebrew.failed = true unless rack.exist?
            rack.exist?
          end
        end
      end

      sig { params(rack: Pathname).returns(String) }
      def installed_formula_full_name(rack)
        name = rack.basename.to_s
        tap = begin
          Keg.from_rack(rack)&.tab&.tap
        rescue JSON::ParserError, SystemCallError, Tap::InvalidNameError
          opoo "Could not identify the tap for #{name} from its installation receipt."
          nil
        end
        return name if tap.nil? || tap.core_tap?

        "#{tap}/#{name}"
      end

      sig { void }
      def list_casks
        if args.full_name?
          casks = args.no_named? ? Cask::Caskroom.casks : args.named.to_resolved_casks
          print_full_names(casks.map(&:full_name))
          return
        end

        casks = if args.no_named?
          require "cask/cask_loader"

          cask_paths = Cask::Caskroom.path.children.select(&:directory?).map do |path|
            if path.symlink?
              real_path = path.realpath
              real_path.basename.to_s
            else
              path.basename.to_s
            end
          end.uniq.sort
          cask_paths.map { |name| Cask::CaskLoader.load_prefer_installed(name) }
        else
          filtered_args = args.named.dup.delete_if do |n|
            Homebrew.failed = true unless Cask::Caskroom.path.join(n).exist?
            !Cask::Caskroom.path.join(n).exist?
          end
          # NamedAargs subclasses array
          T.cast(filtered_args, Homebrew::CLI::NamedArgs).to_resolved_casks
        end
        return if casks.blank?

        Cask::List.list_casks(
          *casks,
          one:       args.public_send(:"1?"),
          full_name: args.full_name?,
          versions:  args.versions?,
        )
      end
    end

    class PrettyListing
      sig { params(path: T.any(String, Pathname, Keg)).void }
      def initialize(path)
        valid_lib_extensions = [".cps", ".dylib", ".pc"]
        Pathname.new(path).children.sort_by { |p| p.to_s.downcase }.each do |pn|
          case pn.basename.to_s
          when "bin", "sbin"
            pn.find { |pnn| puts pnn unless pnn.directory? }
          when "lib"
            print_dir pn do |pnn|
              # dylibs have multiple symlinks and we don't care about them
              valid_lib_extensions.include?(pnn.extname) && !pnn.symlink?
            end
          when ".brew"
            next # Ignore .brew
          else
            if pn.directory?
              if pn.symlink?
                puts "#{pn} -> #{pn.readlink}"
              else
                print_dir pn
              end
            elsif Metafiles.list?(pn.basename.to_s)
              puts pn
            end
          end
        end
      end

      private

      sig { params(root: Pathname, block: T.nilable(T.proc.params(arg0: Pathname).returns(T::Boolean))).void }
      def print_dir(root, &block)
        dirs = []
        remaining_root_files = []
        other = ""

        root.children.sort.each do |pn|
          if pn.directory?
            dirs << pn
          elsif block && yield(pn)
            puts pn
            other = "other "
          elsif pn.basename.to_s != ".DS_Store"
            remaining_root_files << pn
          end
        end

        dirs.each do |d|
          files = []
          d.find { |pn| files << pn unless pn.directory? }
          print_remaining_files files, d
        end

        print_remaining_files remaining_root_files, root, other
      end

      sig { params(files: T::Array[Pathname], root: Pathname, other: String).void }
      def print_remaining_files(files, root, other = "")
        if files.length == 1
          puts files
        elsif files.length > 1
          puts "#{root}/ (#{files.length} #{other}files)"
        end
      end
    end
  end
end
