# typed: strict
# frozen_string_literal: true

class Tab
  sig { params(options: T.nilable(T::Hash[String, T.untyped])).returns(String) }
  def to_json(options = nil)
    attributes = {
      "homebrew_version"         => homebrew_version,
      "used_options"             => used_options.as_flags,
      "unused_options"           => unused_options.as_flags,
      "built_as_bottle"          => built_as_bottle,
      "built_prefix"             => built_prefix,
      "padded_prefix"            => padded_prefix,
      "poured_from_bottle"       => poured_from_bottle,
      "loaded_from_api"          => loaded_from_api,
      "loaded_from_internal_api" => loaded_from_internal_api,
      "installed_on_request"     => installed_on_request,
      "changed_files"            => changed_files&.map(&:to_s),
      "linkage_files"            => linkage_files&.map(&:to_s),
      "binary_relocation_files"  => binary_relocation_files&.map(&:to_s),
      "relocated_build_prefix"   => relocated_build_prefix,
      "relocated_files"          => relocated_files&.map(&:to_s),
      "time"                     => time,
      "source_modified_time"     => source_modified_time.to_i,
      "stdlib"                   => stdlib&.to_s,
      "compiler"                 => compiler.to_s,
      "aliases"                  => aliases,
      "runtime_dependencies"     => runtime_dependencies,
      "source"                   => source,
      "arch"                     => arch,
      "built_on"                 => built_on,
    }
    attributes.delete("stdlib") if attributes["stdlib"].blank?
    attributes.delete("built_prefix") if attributes["built_prefix"].nil?
    attributes.delete("padded_prefix") if attributes["padded_prefix"].nil?
    attributes.delete("linkage_files") if attributes["linkage_files"].nil?
    attributes.delete("binary_relocation_files") if attributes["binary_relocation_files"].nil?
    attributes.delete("relocated_build_prefix") if attributes["relocated_build_prefix"].nil?
    attributes.delete("relocated_files") if attributes["relocated_files"].nil?

    attributes["bottle_relocatable"] = true if bottle_relocatable
    JSON.pretty_generate(attributes, options)
  end

  # A subset of to_json that we care about for bottles.
  sig { returns(T::Hash[String, T.untyped]) }
  def to_bottle_hash
    attributes = {
      "homebrew_version"        => homebrew_version,
      "built_prefix"            => built_prefix,
      "padded_prefix"           => padded_prefix,
      "changed_files"           => changed_files&.map(&:to_s),
      "linkage_files"           => linkage_files&.map(&:to_s),
      "binary_relocation_files" => binary_relocation_files&.map(&:to_s),
      "source_modified_time"    => source_modified_time.to_i,
      "stdlib"                  => stdlib&.to_s,
      "compiler"                => compiler.to_s,
      "runtime_dependencies"    => runtime_dependencies,
      "source"                  => source.slice("scm_revision").compact.presence,
      "arch"                    => arch,
      "built_on"                => built_on,
    }
    attributes.delete("stdlib") if attributes["stdlib"].blank?
    attributes.delete("built_prefix") if attributes["built_prefix"].nil?
    attributes.delete("padded_prefix") if attributes["padded_prefix"].nil?
    attributes.delete("linkage_files") if attributes["linkage_files"].nil?
    attributes.delete("binary_relocation_files") if attributes["binary_relocation_files"].nil?
    attributes.delete("source") if attributes["source"].blank?
    attributes
  end

  sig { void }
  def write
    # If this is a new installation, the cache of installed formulae
    # will no longer be valid.
    Formula.clear_cache unless tabfile&.exist?

    super
  end

  sig { returns(String) }
  def to_s
    s = []
    s << if poured_from_bottle
      "Poured from bottle"
    else
      "Built from source"
    end

    if loaded_from_internal_api
      s << "using the internal formulae.brew.sh API"
    elsif loaded_from_api
      s << "using the formulae.brew.sh API"
    end

    if (t = time)
      s << Time.at(t).strftime("on %Y-%m-%d at %H:%M:%S")
    end

    unless used_options.empty?
      s << "with:"
      s << used_options.to_a.join(" ")
    end
    s.join(" ")
  end
end
