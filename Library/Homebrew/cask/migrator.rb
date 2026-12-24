# typed: strict
# frozen_string_literal: true

require "utils/output"
require "utils/path"

module Cask
  class Migrator
    extend ::Utils::Output::Mixin
    include ::Utils::Output::Mixin

    sig { returns(Cask) }
    attr_reader :old_cask, :new_cask

    sig { params(old_cask: Cask, new_cask: Cask).void }
    def initialize(old_cask, new_cask)
      raise CaskNotInstalledError, new_cask unless new_cask.installed?

      @old_cask = old_cask
      @new_cask = new_cask
    end

    # The old tokens of `new_cask` that are still installed in their own Caskroom directory.
    # A symlinked directory means the cask has already been migrated.
    sig { params(new_cask: Cask, dry_run: T::Boolean).returns(T::Array[String]) }
    def self.old_tokens_needing_migration(new_cask, dry_run: false)
      new_cask.own_old_tokens
              .map { |old_token| Caskroom.token_from_full_token(old_token) }
              .uniq
              .select do |old_token|
        next false if old_token == new_cask.token

        old_caskroom_path = Caskroom.path/old_token
        next false if old_caskroom_path.symlink? || !old_caskroom_path.directory?

        if Caskroom.cask_installed_caskfile(old_token).nil?
          ::Utils::Path.rmdir_if_possible(old_caskroom_path) unless dry_run
          next false
        end

        true
      end
    end

    sig { params(new_cask: Cask, dry_run: T::Boolean).void }
    def self.migrate_if_needed(new_cask, dry_run: false)
      old_tokens_needing_migration(new_cask).each do |old_token|
        new(Cask.new(old_token), new_cask).migrate(dry_run:)
      rescue => e
        onoe e
      end
    end

    sig { params(dry_run: T::Boolean).void }
    def migrate(dry_run: false)
      old_caskfile = old_cask.installed_caskfile
      return if old_caskfile.nil?

      new_caskroom_path = new_cask.caskroom_path
      if new_caskroom_path.directory? && !new_caskroom_path.symlink?
        # Keep the source installed when the destination belongs to another tap.
        if CaskLoader.load_installed_tab(new_cask.token).tap != new_cask.tap
          new_full_name = [new_cask.tap, new_cask.token].compact.join("/")
          raise CaskError, <<~EOS
            #{new_cask.token} is already installed from another tap.
            To switch to the migration target, run:
              brew reinstall --cask #{new_full_name}
          EOS
        end

        uninstall_old_cask(old_caskfile, dry_run:)
      else
        move_old_cask(old_caskfile, dry_run:)
      end
    end

    sig { params(path: Pathname, old_token: String, new_token: String).void }
    def self.replace_caskfile_token(path, old_token, new_token)
      case path.extname
      when ".rb"
        require "prism"

        source = path.read
        parsed = Prism.parse(source)
        header = parsed.value.statements.body.grep(Prism::CallNode).find do |call|
          call.receiver.nil? && call.name == :cask && call.block
        end
        token = header.arguments&.arguments&.first if header
        if !parsed.success? || !token.is_a?(Prism::StringNode) || token.unescaped != old_token
          raise CaskError, "Could not find cask header for #{old_token} in #{path}"
        end

        location, replacement = if token.opening&.start_with?("%")
          [token.location, new_token.inspect]
        else
          [token.content_loc, new_token]
        end
        source.bytesplice(location.start_offset, location.length, replacement)
        path.atomic_write(source)
      when ".json"
        json = JSON.parse(path.read)
        json["token"] = new_token
        path.atomic_write json.to_json
      end
    end
  end

  require_relative "migrator/migration"
end
