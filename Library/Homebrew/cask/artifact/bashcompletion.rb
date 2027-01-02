# typed: strict
# frozen_string_literal: true

require "cask/artifact/shellcompletion"

module Cask
  module Artifact
    # Artifact corresponding to the `bash_completion` stanza.
    class BashCompletion < ShellCompletion
      sig { override.params(target: T.any(String, Pathname), base_dir: T.nilable(Pathname)).returns(Pathname) }
      def resolve_target(target, base_dir: nil)
        new_name = File.basename(target, File.extname(target))
        odebug "Renaming completion #{target} to #{new_name}"

        config.bash_completion/new_name
      end
    end
  end
end
