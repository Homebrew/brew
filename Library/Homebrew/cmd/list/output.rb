# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class List
      private

      sig { params(names: T::Array[String], one_per_line: T::Boolean).void }
      def print_full_names(names, one_per_line:)
        return if names.empty?

        names.sort!(&Cask::List::TAP_AND_NAME_COMPARISON)
        puts(one_per_line ? names : Formatter.columns(names))
      end

      # A broken symlink in the Caskroom (e.g. a dangling cask rename alias) lists
      # like an installed cask but cannot load or uninstall, so flag it.
      # Keep in sync with the broken-symlink warning in `homebrew-list` in
      # Library/Homebrew/list.sh.
      sig { void }
      def warn_about_broken_caskroom_symlinks
        broken_symlinks = Cask::Caskroom.path.glob("*").select { |child| child.symlink? && !child.exist? }
        return if broken_symlinks.empty?

        symlinks = broken_symlinks.map(&:basename).sort.join(", ")
        opoo "Broken Caskroom symlinks (`brew cleanup` removes them): #{symlinks}"
      end

      # Keep in sync with `homebrew-list-formula-versions` in
      # Library/Homebrew/list.sh.
      sig { void }
      def filtered_list
        names = if args.no_named?
          Formula.racks
        else
          racks = args.named.map { |n| Formulary.to_rack(n) }
          racks.select do |rack|
            Homebrew.failed = true unless rack.exist?
            rack.exist?
          end
        end
        names.sort.each do |d|
          versions = d.subdirs.map { |pn| pn.basename.to_s }
          next if args.multiple? && versions.length < 2

          puts "#{d.basename} #{versions.join(" ")}"
        end
      end

      sig { void }
      def list_casks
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
  end
end
