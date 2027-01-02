# typed: strict
# frozen_string_literal: true

module Formulary
  # Enable the factory cache.
  #
  # @api internal
  sig { void }
  def self.enable_factory_cache!
    @factory_cache_enabled = T.let(true, T.nilable(TrueClass))
    cache[platform_cache_tag] ||= {}
    cache[platform_cache_tag][:formulary_factory] ||= {}
  end

  sig { returns(T::Boolean) }
  def self.factory_cached?
    !!@factory_cache_enabled
  end

  sig { returns(String) }
  def self.platform_cache_tag
    platform = "#{Homebrew::SimulateSystem.current_os}_#{Homebrew::SimulateSystem.current_arch}"
    Context.current.metadata_only? ? "#{platform}_metadata" : platform
  end
  private_class_method :platform_cache_tag

  sig {
    returns({
      api:               T.nilable(T::Hash[String, T.class_of(Formula)]),
      formulary_factory: T.nilable(T::Hash[String, Formula]),
      path:              T.nilable(T::Hash[String, T.class_of(Formula)]),
    })
  }
  def self.platform_cache
    cache[platform_cache_tag] ||= {}
    cache.fetch(platform_cache_tag)
  end

  sig { returns(T::Hash[String, Formula]) }
  def self.factory_cache
    cache[platform_cache_tag] ||= {}
    cache[platform_cache_tag][:formulary_factory] ||= {}
  end

  sig { params(path: T.any(String, Pathname)).returns(T::Boolean) }
  def self.formula_class_defined_from_path?(path)
    platform_cache.key?(:path) && platform_cache.fetch(:path).key?(path.to_s)
  end

  sig { params(name: String).returns(T::Boolean) }
  def self.formula_class_defined_from_api?(name)
    platform_cache.key?(:api) && platform_cache.fetch(:api).key?(name)
  end

  sig { params(path: T.any(String, Pathname)).returns(T.class_of(Formula)) }
  def self.formula_class_get_from_path(path)
    platform_cache.fetch(:path).fetch(path.to_s)
  end

  sig { params(name: String).returns(T.class_of(Formula)) }
  def self.formula_class_get_from_api(name)
    platform_cache.fetch(:api).fetch(name)
  end

  sig { void }
  def self.clear_cache
    platform_cache.each do |type, cached_objects|
      next if type == :formulary_factory

      cached_objects.each_value do |klass|
        class_name = klass.name

        # Already removed from namespace.
        next if class_name.nil?

        namespace = Utils.deconstantize(class_name)
        next if Utils.deconstantize(namespace) != name

        remove_const(Utils.demodulize(namespace).to_sym)
      end
    end

    super
  end
end
