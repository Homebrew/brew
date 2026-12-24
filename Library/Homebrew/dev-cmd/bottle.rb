# typed: strict
# frozen_string_literal: true

require "system_command"
require "utils/interrupts"

require "abstract_command"
require "fileutils"
require "formula"
require "utils/bottles"
require "tab"
require "sbom"
require "keg"
require "formula_versions"
require "erb"
require "utils/gzip"
require "api"
require "extend/hash/deep_merge"
require "metafiles"
require "utils/github"

module Homebrew
  module DevCmd
    class Bottle < AbstractCommand
      include FileUtils

      class BottlingResult < T::Struct
        const :tab, T.nilable(Tab)
        const :relocatable, T::Boolean
        const :skip_relocation, T::Boolean
        const :binary_relocation_diagnostics, T::Array[T::Hash[String, T.any(String, Integer)]]
      end

      BOTTLE_ERB = T.let(<<-EOS.freeze, String)
  bottle do
    <% if [HOMEBREW_BOTTLE_DEFAULT_DOMAIN.to_s,
           "#{HOMEBREW_BOTTLE_DEFAULT_DOMAIN}/bottles"].exclude?(root_url) %>
    root_url <%= root_url.inspect %><% if root_url_using.present? %>,
      using: <%= root_url_using %>
    <% end %>
    <% end %>
    <% if rebuild.positive? %>
    rebuild <%= rebuild %>
    <% end %>
    <% sha256_lines.each do |line| %>
    <%= line %>
    <% end %>
  end
      EOS

      MAXIMUM_STRING_MATCHES = 100

      ALLOWABLE_HOMEBREW_REPOSITORY_LINKS = T.let([
        %r{#{Regexp.escape(HOMEBREW_LIBRARY.to_s)}/Homebrew/os/(?:mac|linux)/pkgconfig},
      ].freeze, T::Array[Regexp])

      cmd_args do
        description <<~EOS
          Generate a bottle (binary package) from a formula that was installed with
          `--build-bottle`.
          If the formula specifies a rebuild version, it will be incremented in the
          generated DSL. Passing `--keep-old` will attempt to keep it at its original
          value, while `--no-rebuild` will remove it.
        EOS
        switch "--skip-relocation",
               description: "Do not check if the bottle can be marked as relocatable."
        switch "--force-core-tap",
               description: "Build a bottle even if <formula> is not in `homebrew/core` or any installed taps."
        switch "--no-rebuild",
               description: "If the formula specifies a rebuild version, remove it from the generated DSL."
        switch "--keep-old",
               description: "If the formula specifies a rebuild version, attempt to preserve its value in the " \
                            "generated DSL."
        switch "--json",
               description: "Write bottle information to a JSON file, which can be used as the value for " \
                            "`--merge`."
        switch "--merge",
               description: "Generate an updated bottle block for a formula and optionally merge it into the " \
                            "formula file. Instead of a formula name, requires the path to a JSON file generated " \
                            "with `brew bottle --json` <formula>."
        switch "--write",
               depends_on:  "--merge",
               description: "Write changes to the formula file. A new commit will be generated unless " \
                            "`--no-commit` is passed."
        switch "--no-commit",
               depends_on:  "--write",
               description: "When passed with `--write`, a new commit will not generated after writing changes " \
                            "to the formula file."
        switch "--only-json-tab",
               depends_on:  "--json",
               description: "When passed with `--json`, the tab will be written to the JSON file but not the bottle."
        switch "--no-all-checks",
               depends_on:  "--merge",
               description: "Don't try to create an `all` bottle or stop a no-change upload."
        flag   "--committer=",
               description: "Specify a committer name and email in `git`'s standard author format.",
               odisabled:   true
        flag   "--root-url=",
               description: "Use the specified <URL> as the root of the bottle's URL instead of Homebrew's default."
        flag   "--root-url-using=",
               description: "Use the specified download strategy class for downloading the bottle's URL instead of " \
                            "Homebrew's default."

        conflicts "--no-rebuild", "--keep-old"

        named_args [:installed_formula, :file], min: 1, without_api: true
      end

      sig { override.void }
      def run
        if args.merge?
          Utils::GemSetup.install_bundler_gems!(groups: ["ast"])
          merge_json_files(parse_json_files(args.named)).each do |formula_name, bottle_hash|
            merge_bottle(formula_name, bottle_hash)
          end
          return
        end

        Utils::GemSetup.install_bundler_gems!(groups: ["bottle"])

        gnu_tar_formula_ensure_installed_if_needed! if args.only_json_tab?

        args.named.to_resolved_formulae(uniq: false).each do |formula|
          bottle_formula formula
        end
      end
    end

    require_relative "bottle/output"
    require_relative "bottle/json"
    require_relative "bottle/relocation"
    require_relative "bottle/keg"
    require_relative "bottle/tar"
    require_relative "bottle/formula"
    require_relative "bottle/specification"
    require_relative "bottle/merge"
  end
end

require "extend/os/dev-cmd/bottle"
