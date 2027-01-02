# typed: strict
# frozen_string_literal: true

require "rubocops/shared/helper_functions"

module RuboCop
  module Cop
    # This module checks the file permissions of both formulae and casks.
    module FilePermissionsHelper
      include HelperFunctions

      sig { params(node: RuboCop::AST::Node).void }
      def audit_file_permissions(node)
        file_path = processed_source.file_path
        return if file_path.nil? || !File.file?(file_path)

        # Don't use `File.executable?` as it respects ACLs, which Git doesn't track.
        mode = File.stat(file_path).mode
        wanted = if mode.anybits?(0111)
          "a-x"
        # Codespaces routinely sets other incorrect permissions but Git doesn't track those.
        elsif ENV["CODESPACES"] || ENV["HOMEBREW_CODESPACES"]
          nil
        elsif !mode.allbits?(0444)
          "a+r"
        elsif mode.nobits?(0200)
          "u+w"
        elsif mode.anybits?(0002)
          "o-w"
        end
        return if wanted.nil?

        offending_node(node)
        problem format("Incorrect file permissions (%03<actual>o): chmod %<wanted>s %<path>s",
                       actual: mode & 0777, wanted:, path: file_path)
      end
    end
  end
end
