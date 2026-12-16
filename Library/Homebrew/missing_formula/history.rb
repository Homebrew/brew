# typed: strict
# frozen_string_literal: true

module Homebrew
  module MissingFormula
    sig { params(name: String).returns(T.nilable(String)) }
    def self.tap_migration_reason(name)
      message = T.let(nil, T.nilable(String))

      Tap.each do |old_tap|
        new_tap = old_tap.tap_migrations[name]
        next unless new_tap

        same_tap = new_tap == name
        migrated_tap_name = Utils.tap_from_full_name(new_tap)
        same_tap_new_name = !same_tap && migrated_tap_name.nil? && new_tap.exclude?("/")
        new_tap_name = if migrated_tap_name
          migrated_tap_name
        elsif new_tap.include?("/")
          new_tap
        elsif same_tap_new_name
          old_tap.name
        end
        new_tap_new_name = if migrated_tap_name
          Utils.name_from_full_name(new_tap)
        elsif same_tap_new_name
          new_tap
        end

        message = if same_tap
          "It was migrated from a formula to a cask.\n"
        else
          "It was migrated from #{old_tap} to #{new_tap}.\n"
        end

        install_cmd = if new_tap_name&.start_with?("homebrew/cask") || same_tap
          "install --cask"
        else
          "install"
        end
        new_tap_new_name ||= name

        message += if same_tap || same_tap_new_name || new_tap_name == CoreTap.instance.name
          "You can install it by running:\n"
        else
          <<~EOS
            You can access it again by running:
              brew tap #{new_tap_name}
            And then you can install it by running:
          EOS
        end
        message += "  brew #{install_cmd} #{new_tap_new_name}\n"
        break
      end

      message
    end

    sig { params(name: String, silent: T::Boolean).returns(T.nilable(String)) }
    def self.deleted_reason(name, silent: false)
      path = Formulary.path name
      return if File.exist? path

      tap = Tap.from_path(path)
      return if tap.nil? || !File.exist?(tap.path)

      relative_path = path.relative_path_from tap.path

      tap.path.cd do
        unless silent
          ohai "Searching for a previously deleted formula (in the last month)..."
          if (tap.path/".git/shallow").exist?
            opoo <<~EOS
              #{tap} is shallow clone. To get its complete history, run:
                git -C "$(brew --repo #{tap})" fetch --unshallow

            EOS
          end
        end

        # Optimization for the core tap which has many monthly commits
        if tap.core_tap?
          # Check if the formula has been deleted in the last month.
          deleted_formula = Utils.popen_read(Utils::Git.git, "diff", "--diff-filter=D", "--name-only",
                                             "@{'1 month ago'}", "--", relative_path)

          if deleted_formula.blank?
            ofail "No previously deleted formula found." unless silent
            return
          end
        end

        # Find commit where formula was deleted in the last month.
        hash, short_hash, *commit_message, relative_path_string =
          Utils.popen_read(Utils::Git.git, "log", "--since=1 month ago", "--diff-filter=D", "--name-only",
                           "--max-count=1", "--format=%H%n%h%n%B", "--", relative_path)
               .lines
               .map(&:chomp)

        if hash.blank? || short_hash.blank? || relative_path_string.blank?
          ofail "No previously deleted formula found." unless silent
          return
        end

        commit_message = commit_message.reject(&:empty?).join("\n  ")

        commit_message.sub!(/ \(#(\d+)\)$/, " (#{tap.issues_url}/\\1)")
        commit_message.gsub!(/(Closes|Fixes) #(\d+)/, "\\1 #{tap.issues_url}/\\2")

        <<~EOS
          #{name} was deleted from #{tap.name} in commit #{short_hash}:
            #{commit_message}

          To show the formula before removal, run:
            git -C "$(brew --repo #{tap})" show #{short_hash}^:#{relative_path_string}

          If you still use this formula, consider creating your own tap:
            #{Formatter.url("https://docs.brew.sh/How-to-Create-and-Maintain-a-Tap")}
        EOS
      end
    end
  end
end
