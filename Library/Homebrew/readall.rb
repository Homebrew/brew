# typed: strict
# frozen_string_literal: true

require "formula"
require "cask/cask_loader"
require "tempfile"
require "utils/output"
require "readall/casks"
require "readall/parallel"

# Helper module for validating syntax in taps.
module Readall
  extend T::Generic
  extend Cacheable
  extend Utils::Output::Mixin

  Cache = type_template { { fixed: T::Hash[Symbol, T.untyped] } }

  private_class_method :cache

  MIN_FILES_PER_WORKER = 4
  private_constant :MIN_FILES_PER_WORKER

  # Buffers Ruby compile warnings from {.syntax_errors_or_warnings?} so they
  # can be filtered before being printed to `$stderr`.
  module WarningBuffer
    sig { params(message: String, category: T.nilable(Symbol)).void }
    def warn(message, category: nil)
      buffer = Readall.warning_buffer
      if buffer
        buffer << message
      else
        super
      end
    end
  end
  private_constant :WarningBuffer
  Warning.singleton_class.prepend(WarningBuffer)

  @warning_buffer = T.let(nil, T.nilable(T::Array[String]))

  class << self
    sig { returns(T.nilable(T::Array[String])) }
    attr_accessor :warning_buffer
  end

  sig { params(alias_dir: Pathname, formula_dir: Pathname).returns(T::Boolean) }
  def self.valid_aliases?(alias_dir, formula_dir)
    return true unless alias_dir.directory?

    formula_basenames = Set.new(formula_dir.glob("**/*.rb").map { |formula_file| formula_file.basename.to_s })

    failed = T.let(false, T::Boolean)
    alias_dir.each_child do |f|
      if !f.symlink?
        onoe "Non-symlink alias: #{f}"
        failed = true
      elsif !f.file?
        onoe "Non-file alias: #{f}"
        failed = true
      end

      if formula_basenames.include?("#{f.basename}.rb")
        onoe "Formula duplicating alias: #{f}"
        failed = true
      end
    end
    !failed
  end

  sig {
    params(
      tap: Tap, bottle_tag: T.nilable(Utils::Bottles::Tag), files: T.nilable(T::Array[Pathname]),
    ).returns(T::Boolean)
  }
  def self.valid_formulae?(tap, bottle_tag: nil, files: nil)
    cache[:valid_formulae] ||= {}

    success = T.let(true, T::Boolean)
    (files || tap.formula_files).each do |file|
      valid = cache[:valid_formulae][file]
      next if valid == true || valid&.include?(bottle_tag)

      formula_name = file.basename(".rb").to_s
      readall_formula = Formulary.load_formula(
        formula_name, file, Formulary.formula_contents(file), "ReadallNamespace",
        flags: [], ignore_errors: false
      ).new(formula_name, file, :stable, tap:)
      readall_formula.to_hash
      cache[:valid_formulae][file] = if readall_formula.on_system_blocks_exist?
        [bottle_tag, *cache[:valid_formulae][file]]
      else
        true
      end
    rescue Interrupt
      raise
    # Handle all possible exceptions reading formulae.
    rescue Exception => e # rubocop:disable Lint/RescueException
      onoe "Invalid formula (#{bottle_tag}): #{file}"
      $stderr.puts e
      success = false
    end
    success
  end

  sig {
    params(
      tap:                  Tap,
      aliases:              T::Boolean,
      no_simulate:          T::Boolean,
      os_arch_combinations: T::Array[[Symbol, Symbol]],
      formula_files:        T.nilable(T::Array[Pathname]),
      cask_files:           T.nilable(T::Array[Pathname]),
    ).returns(T::Boolean)
  }
  def self.valid_tap?(tap, aliases: false, no_simulate: false,
                      os_arch_combinations: OnSystem::ALL_OS_ARCH_COMBINATIONS, formula_files: nil, cask_files: nil)
    success = true

    if aliases
      valid_aliases = valid_aliases?(tap.alias_dir, tap.formula_dir)
      success = false unless valid_aliases
    end

    items = (formula_files || tap.formula_files).map { |file| [:formula, file] } +
            (cask_files || tap.cask_files).map { |file| [:cask, file] }

    all_files_valid = parallel_slices_valid?(items) do |slice|
      formula_files = slice.filter_map { |type, file| file if type == :formula }
      cask_files = slice.filter_map { |type, file| file if type == :cask }

      slice_success = T.let(true, T::Boolean)
      if no_simulate
        slice_success = false unless valid_formulae?(tap, files: formula_files)
        slice_success = false unless valid_casks?(tap, files: cask_files)
      else
        os_arch_combinations.each do |os, arch|
          bottle_tag = Utils::Bottles::Tag.new(system: os, arch:)
          Homebrew::SimulateSystem.with(os:, arch:) do
            slice_success = false unless valid_formulae?(tap, bottle_tag:, files: formula_files)
            slice_success = false unless valid_casks?(tap, os_name: os, arch:, files: cask_files)
          end
        end
      end
      slice_success
    end
    success = false unless all_files_valid

    success
  end
end

require "extend/os/readall"
