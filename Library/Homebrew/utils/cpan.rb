# typed: strict
# frozen_string_literal: true

require "utils/output"

# Helper functions for updating CPAN resources.
module CPAN
  METACPAN_URL_PREFIX = "https://cpan.metacpan.org/authors/id/"
  CPAN_ARCHIVE_REGEX = /^(.+)-([0-9.v]+)\.(?:tar\.gz|tgz)$/
  private_constant :METACPAN_URL_PREFIX, :CPAN_ARCHIVE_REGEX

  extend Utils::Output::Mixin

  # Represents a Perl package from an existing resource.
  class Package
    sig { params(resource_name: String, resource_url: String).void }
    def initialize(resource_name, resource_url)
      @cpan_info = T.let(nil, T.nilable([String, String, String, T.nilable(String)]))
      @resource_name = resource_name
      @resource_url = resource_url
      @is_cpan_url = T.let(resource_url.start_with?(METACPAN_URL_PREFIX), T::Boolean)
    end

    sig { returns(String) }
    def name
      @resource_name
    end

    sig { returns(T.nilable(String)) }
    def current_version
      extract_version_from_url if @current_version.blank?
      @current_version
    end

    sig { returns(T::Boolean) }
    def valid_cpan_package?
      @is_cpan_url
    end

    # Get latest release information from MetaCPAN API.
    sig { returns(T.nilable([String, String, String, T.nilable(String)])) }
    def latest_cpan_info
      return @cpan_info if @cpan_info.present?
      return unless valid_cpan_package?

      metadata_url = "https://fastapi.metacpan.org/v1/download_url/#{@resource_name}"
      result = Utils::Curl.curl_output(metadata_url, "--location", "--fail")
      return unless result.status.success?

      begin
        json = JSON.parse(result.stdout)
      rescue JSON::ParserError
        return
      end

      download_url = json["download_url"]
      return unless download_url

      checksum = json["checksum_sha256"]
      return unless checksum

      @cpan_info = [@resource_name, download_url, checksum, json["version"]]
    end

    sig { returns(String) }
    def to_s
      @resource_name
    end

    private

    sig { returns(T.nilable(String)) }
    def extract_version_from_url
      return unless @is_cpan_url

      match = File.basename(@resource_url).match(CPAN_ARCHIVE_REGEX)
      return unless match

      @current_version = T.let(match[2], T.nilable(String))
    end
  end

  # Update CPAN resources in a formula.
  sig {
    params(
      formula:       Formula,
      print_only:    T::Boolean,
      quiet:         T::Boolean,
      verbose:       T::Boolean,
      ignore_errors: T::Boolean,
    ).returns(T::Boolean)
  }
  def self.update_perl_resources!(formula, print_only: false, quiet: false, verbose: false, ignore_errors: false)
    cpan_resources, other_resources = formula.resources.partition do |resource|
      resource.url.to_s.start_with?(METACPAN_URL_PREFIX)
    end

    validate_resources!(formula, cpan_resources, other_resources, print_only:)

    show_info = !print_only && !quiet

    ohai "Found #{cpan_resources.length} CPAN resources to update" if show_info

    require "utils/ast"

    existing_blocks = existing_resource_blocks(formula, cpan_resources)
    dropped_patches = cpan_resources.reject { |resource| resource.patches.empty? }.map(&:name)
    new_resource_blocks = ""
    package_errors = ""
    updated_count = 0

    cpan_resources.each do |resource|
      package = Package.new(resource.name, resource.url.to_s)

      ohai "Checking \"#{resource.name}\" for updates..." if show_info

      info = package.latest_cpan_info

      unless info
        message = "Unable to resolve \"#{resource.name}\""
        odie message unless ignore_errors

        package_errors += "  # RESOURCE-ERROR: #{message}\n"
        next
      end

      name, url, checksum, new_version = info
      updated_count += 1 if resource_updated?(resource, package, new_version, show_info:)

      new_resource_blocks += resource_block(resource, existing_blocks[name], url:, checksum:, dropped_patches:)
    end

    opoo "Patches not kept for resources: #{dropped_patches.join(", ")}" if dropped_patches.any?

    resource_section = [package_errors.presence, new_resource_blocks].compact.join("\n")

    if print_only
      puts resource_section.chomp
      return true
    end

    write_updated_resources(formula, resource_section, quiet:, updated_count:, errors: package_errors.present?)

    true
  end

  sig {
    params(resource: Resource, package: Package, new_version: T.nilable(String), show_info: T::Boolean)
      .returns(T::Boolean)
  }
  private_class_method def self.resource_updated?(resource, package, new_version, show_info:)
    current_version = package.current_version
    return false unless current_version

    if new_version && current_version != new_version
      ohai "\"#{resource.name}\": #{current_version} -> #{new_version}" if show_info
      return true
    end

    ohai "\"#{resource.name}\": already up to date (#{current_version})" if show_info
    false
  end

  sig {
    params(formula: Formula, resource_section: String, quiet: T::Boolean, updated_count: Integer, errors: T::Boolean)
      .void
  }
  def self.write_updated_resources(formula, resource_section, quiet:, updated_count:, errors:)
    ohai "Updating resource blocks" unless quiet
    formula_ast = Utils::AST::FormulaAST.new(formula.path.read)
    if formula_ast.replace_resource_stanzas(
      resource_section,
      replace_existing: formula.resources.any? { |resource| !resource.name.start_with?("homebrew-") },
    ) == :multiple_groups
      odie "Unable to update resource blocks for \"#{formula.name}\" automatically. Please update them manually."
    end
    formula.path.atomic_write(formula_ast.process)

    if errors
      ofail "Unable to resolve some dependencies. Please check #{formula.path} for RESOURCE-ERROR comments."
    elsif updated_count.positive?
      unless quiet
        ohai "Updated #{updated_count} CPAN #{Utils.pluralize("resource", updated_count)}"
      end
    end
  end
  private_class_method :write_updated_resources

  sig { params(formula: Formula, cpan_resources: T::Array[Resource]).returns(T::Hash[String, String]) }
  def self.existing_resource_blocks(formula, cpan_resources)
    # The last resource with a repeated name, e.g. in `stable` and `head`, may be inactive.
    Utils::AST.resource_blocks_from_formula(formula.path.read).select do |name, block|
      cpan_resources.any? { |resource| resource.name == name && block.include?(resource.url.to_s) }
    end
  end
  private_class_method :existing_resource_blocks

  sig {
    params(formula: Formula, cpan_resources: T::Array[Resource], other_resources: T::Array[Resource],
           print_only: T::Boolean).void
  }
  def self.validate_resources!(formula, cpan_resources, other_resources, print_only:)
    odie "\"#{formula.name}\" has no CPAN resources to update." if cpan_resources.empty?
    return if print_only

    non_cpan_resource_names = other_resources.map(&:name)
    livecheck_resource_names = cpan_resources.select(&:livecheck_defined?).map(&:name)
    odie <<~EOS unless non_cpan_resource_names.empty?
      "#{formula.name}" contains non-CPAN resources: #{non_cpan_resource_names.sort.join(", ")}
      Please update the resources manually.
    EOS
    odie <<~EOS unless livecheck_resource_names.empty?
      "#{formula.name}" contains CPAN resources with livecheck blocks: #{livecheck_resource_names.sort.join(", ")}
      Please update the resources manually.
    EOS
  end
  private_class_method :validate_resources!

  sig {
    params(resource: Resource, block: T.nilable(String), url: String, checksum: String,
           dropped_patches: T::Array[String]).returns(String)
  }
  def self.resource_block(resource, block, url:, checksum:, dropped_patches:)
    name = resource.name
    if block && (resource.url != url || resource.checksum&.hexdigest != checksum)
      block = Utils::AST.update_resource_block(name, block, url:, checksum:)
    end
    dropped_patches.delete(name) if block
    block ||= <<~EOS.chomp
      resource "#{name}" do
        url "#{url}"
        sha256 "#{checksum}"
      end
    EOS
    # Resources in `on_*` blocks are indented further. Only align them if that keeps strings, e.g. inline patches.
    aligned_block = block.gsub(/^#{block[/^ *(?=end\z)/]}/, "  ").lstrip
    block = aligned_block if Utils::AST.process_source(aligned_block).last == Utils::AST.process_source(block).last
    "  #{block}\n\n"
  end
  private_class_method :resource_block
end
