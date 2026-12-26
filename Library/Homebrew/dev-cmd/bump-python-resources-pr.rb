# typed: strict
# frozen_string_literal: true

require "abstract_command"
require "bump"
require "formula"
require "json"
require "utils/github"

module Homebrew
  module DevCmd
    class BumpPythonResourcesPr < AbstractCommand
      Result = T.type_alias { T::Hash[Symbol, T.any(String, T::Boolean)] }

      cmd_args do
        description <<~EOS
          Update vulnerable PyPI resources in <formula>, bump its revision, and create a pull request.
        EOS
        switch "-n", "--dry-run",
               description: "Print what would be done rather than creating a pull request."
        switch "--no-fork",
               description: "Don't try to fork the repository."
        switch "--install-dependencies",
               description: "Install missing dependencies required to update resources."
        comma_array "--packages=",
                    description: "Names of vulnerable Python packages that must be updated."
        flag   "--branch=",
               description: "Branch name to use for the pull request."
        flag   "--message=",
               description: "Message to prepend to the pull request body."
        flag   "--output=",
               description: "Write the JSON result to this file instead of standard output. " \
                            "Use this when parsing the result, as progress is also printed to standard output."

        named_args :formula, number: 1, without_api: true

        hide_from_man_page!
      end

      sig { override.void }
      def run
        raise UsageError, "`--packages` must name at least one vulnerable Python package." if args.packages.blank?

        Utils::GemSetup.install_bundler_gems!(groups: ["ast"])
        require "utils/ast"
        require "utils/pypi"

        packages = args.packages.to_a.map { |package| PyPI.normalize_python_package(package) }.uniq

        formula = args.named.to_formulae.fetch(0)
        json = JSON.generate(bump_resources(formula, packages))
        if (output = args.output)
          File.write(output, "#{json}\n")
        else
          puts json
        end
      end
    end

    require_relative "bump_python_resources_pr/resources"
  end
end
