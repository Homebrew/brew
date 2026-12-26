# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class List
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
          args.named.filter_map do |name|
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
        end

        puts pinned.sort(&Cask::List::TAP_AND_NAME_COMPARISON)
      end

      private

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
    end
  end
end
