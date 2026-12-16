# typed: strict
# frozen_string_literal: true

module MachOShim
  # Returns the deleted rpath, or nil when there's nothing to delete.
  sig { params(rpath: String, strict: T::Boolean, write: T::Boolean).returns(T.nilable(String)) }
  def delete_rpath(rpath, strict: true, write: true)
    candidates = rpaths(resolve_variable_references: false).select do |r|
      resolve_variable_name(r) == resolve_variable_name(rpath)
    end

    # Delete the last instance to avoid changing the order in which rpaths are searched.
    rpath_to_delete = candidates.last
    # Avoid writing the whole binary back to disk when there's nothing to delete.
    return if rpath_to_delete.nil?

    macho.delete_rpath(rpath_to_delete, { last: true, strict: })
    macho.write! if write
    rpath_to_delete
  end

  sig { params(old: String, new: String, uniq: T::Boolean, last: T::Boolean, strict: T::Boolean, write: T::Boolean).void }
  def change_rpath(old, new, uniq: false, last: false, strict: true, write: true)
    macho.change_rpath(old, new, { uniq:, last:, strict: })
    macho.write! if write
  end

  sig { params(id: String, strict: T::Boolean, write: T::Boolean).void }
  def change_dylib_id(id, strict: true, write: true)
    macho.change_dylib_id(id, { strict: })
    macho.write! if write
  end

  sig { params(old: String, new: String, strict: T::Boolean, write: T::Boolean).void }
  def change_install_name(old, new, strict: true, write: true)
    macho.change_install_name(old, new, { strict: })
    macho.write! if write
  end

  # Persist edits made with `write: false` in a single write per file.
  sig { void }
  def save_changes
    macho.write!
  end

  sig { params(except: Symbol, resolve_variable_references: T::Boolean).returns(T::Array[String]) }
  def dynamically_linked_libraries(except: :none, resolve_variable_references: true)
    lcs = macho.dylib_load_commands
    lcs.reject! { |lc| lc.flag?(except) } if except != :none
    names = lcs.map { |lc| lc.name.to_s }.uniq
    names.map! { resolve_variable_name(it) } if resolve_variable_references

    names
  end

  sig { params(resolve_variable_references: T::Boolean).returns(T::Array[String]) }
  def rpaths(resolve_variable_references: true)
    names = macho.rpaths
    # Don't recursively resolve rpaths to avoid infinite loops.
    names.map! { |name| resolve_variable_name(name, resolve_rpaths: false) } if resolve_variable_references

    names
  end

  sig { params(name: String, resolve_rpaths: T::Boolean).returns(String) }
  def resolve_variable_name(name, resolve_rpaths: true)
    if name.start_with? "@loader_path"
      Pathname(name.sub("@loader_path", dirname.to_s)).cleanpath.to_s
    elsif name.start_with?("@executable_path") && binary_executable?
      Pathname(name.sub("@executable_path", dirname.to_s)).cleanpath.to_s
    elsif resolve_rpaths && name.start_with?("@rpath") && (target = resolve_rpath(name)).present?
      target
    else
      name
    end
  end

  sig { params(name: String).returns(T.nilable(String)) }
  def resolve_rpath(name)
    target = T.let(nil, T.nilable(String))
    return unless rpaths(resolve_variable_references: true).find do |rpath|
      File.exist?(target = File.join(rpath, name.delete_prefix("@rpath")))
    end

    target
  end
end
