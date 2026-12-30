# typed: strict
# frozen_string_literal: true

require "rubocops/shared/file_permissions_helper"

module RuboCop
  module Cop
    module Cask
      # Makes sure that a cask's file permissions are correct.
      # See the {FilePermissionsHelper} module for details of the checks.
      class FilePermissions < Base
        include CaskHelp
        include FilePermissionsHelper

        sig { override.params(cask_block: RuboCop::Cask::AST::CaskBlock).void }
        def on_cask(cask_block)
          audit_file_permissions(cask_block.header.method_node)
        end
      end
    end
  end
end
