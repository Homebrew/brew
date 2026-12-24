# typed: strict
# frozen_string_literal: true

require "abstract_command"
require "utils/bottles"
require "utils/git"
require "formulary"
require "software_spec"
require "tap"

module Homebrew
  module DevCmd
    class Extract < AbstractCommand
      cmd_args do
        usage_banner "`extract` [`--version=`] [`--git-revision=`] [`--force`] <formula> <tap>"
        description <<~EOS
          Look through repository history to find the most recent version of <formula> and
          create a copy in <tap>. Specifically, the command will create the new
          formula file at <tap>`/Formula/`<formula>`@`<version>`.rb`. If the tap is not
          installed yet, attempt to install/clone the tap before continuing. To extract
          a formula from a tap that is not `homebrew/core` use its fully-qualified form of
          <user>`/`<repo>`/`<formula>.
        EOS
        flag   "--git-revision=",
               description: "Search for the specified <version> of <formula> starting at <revision> instead of HEAD."
        flag   "--version=",
               description: "Extract the specified <version> of <formula> instead of the most recent."
        switch "-f", "--force",
               description: "Overwrite the destination formula if it already exists."

        named_args [:formula, :tap], number: 2, without_api: true
      end

      private

      sig { params(repo: Pathname, name: String, file: Pathname, rev: String).returns(T.nilable(Formula)) }
      def formula_at_revision(repo, name, file, rev)
        return if rev.empty?

        contents = Utils::Git.last_revision_of_file(repo, file, before_commit: rev)
        contents.gsub!("@url=", "url ")
        contents.gsub!("require 'brewkit'", "require 'formula'")
        contents = Utils::Bottles.without_bottle_stanza(contents, Formulary.class_s(name))
        with_monkey_patch { Formulary.from_contents(name, file, contents, ignore_errors: true) }
      end

      sig { params(_block: T.proc.void).returns(T.untyped) }
      def with_monkey_patch(&_block)
        DependencyCollector.clear_cache

        BottleSpecification.class_eval do
          if method_defined?(:method_missing) || private_method_defined?(:method_missing)
            send(:alias_method, :old_method_missing, :method_missing)
            send(:private, :old_method_missing)
          end
          define_method(:method_missing) do |*_|
            # do nothing
          end
          send(:private, :method_missing)
        end

        Module.class_eval do
          if method_defined?(:method_missing) || private_method_defined?(:method_missing)
            send(:alias_method, :old_method_missing, :method_missing)
            send(:private, :old_method_missing)
          end
          define_method(:method_missing) do |*_|
            # do nothing
          end
          send(:private, :method_missing)
        end

        Resource.class_eval do
          if method_defined?(:method_missing) || private_method_defined?(:method_missing)
            send(:alias_method, :old_method_missing, :method_missing)
            send(:private, :old_method_missing)
          end
          define_method(:method_missing) do |*_|
            # do nothing
          end
          send(:private, :method_missing)
        end

        DependencyCollector.class_eval do
          if method_defined?(:parse_symbol_spec) || private_method_defined?(:parse_symbol_spec)
            send(:alias_method, :old_parse_symbol_spec, :parse_symbol_spec)
            send(:private, :old_parse_symbol_spec)
          end
          define_method(:parse_symbol_spec) do |*_|
            # do nothing
          end
          send(:private, :parse_symbol_spec)
        end

        yield
      ensure
        BottleSpecification.class_eval do
          if method_defined?(:old_method_missing) || private_method_defined?(:old_method_missing)
            send(:alias_method, :method_missing, :old_method_missing)
            send(:private, :method_missing)
            send(:undef_method, :old_method_missing)
          end
        end

        Module.class_eval do
          if method_defined?(:old_method_missing) || private_method_defined?(:old_method_missing)
            send(:alias_method, :method_missing, :old_method_missing)
            send(:private, :method_missing)
            send(:undef_method, :old_method_missing)
          end
        end

        Resource.class_eval do
          if method_defined?(:old_method_missing) || private_method_defined?(:old_method_missing)
            send(:alias_method, :method_missing, :old_method_missing)
            send(:private, :method_missing)
            send(:undef_method, :old_method_missing)
          end
        end

        DependencyCollector.class_eval do
          if method_defined?(:old_parse_symbol_spec) || private_method_defined?(:old_parse_symbol_spec)
            send(:alias_method, :parse_symbol_spec, :old_parse_symbol_spec)
            send(:private, :parse_symbol_spec)
            send(:undef_method, :old_parse_symbol_spec)
          end
        end
        DependencyCollector.clear_cache
      end
    end

    require_relative "extract/extraction"
  end
end
