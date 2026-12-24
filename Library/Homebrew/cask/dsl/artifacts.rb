# typed: strict
# frozen_string_literal: true

module Cask
  class DSL
    sig { returns(Pathname) }
    def caskroom_path
      cask.caskroom_path
    end

    # The staged location for this cask, including version number.
    #
    # @api public
    sig { returns(Pathname) }
    def staged_path
      return @staged_path if @staged_path

      cask_version = version || :unknown
      @staged_path = caskroom_path.join(cask_version.to_s)
    end

    ORDINARY_ARTIFACT_CLASSES.each do |klass|
      define_method(klass.dsl_key) do |*args, **kwargs|
        T.bind(self, DSL)
        if [*artifacts.map(&:class), klass].include?(Artifact::StageOnly) &&
           artifacts.map(&:class).intersect?(ACTIVATABLE_ARTIFACT_CLASSES)
          raise CaskInvalidError.new(cask, "'stage_only' must be the only activatable artifact.")
        end

        artifacts.add(klass.from_args(cask, *args, **kwargs))
      rescue CaskInvalidError
        raise
      rescue => e
        raise CaskInvalidError.new(cask, "invalid '#{klass.dsl_key}' stanza: #{e}")
      end
    end

    ARTIFACT_BLOCK_CLASSES.each do |klass|
      [klass.dsl_key, klass.uninstall_dsl_key].each do |dsl_key|
        define_method(dsl_key) do |&block|
          T.bind(self, DSL)
          odeprecated "`#{dsl_key}`", "`#{dsl_key}_steps`"
          artifacts.add(klass.new(cask, dsl_key => block))
        end
      end
    end

    INSTALL_STEP_ARTIFACT_CLASSES.each do |klass|
      define_method(klass.dsl_key) do |steps = nil, **kwargs, &block|
        T.bind(self, DSL)
        steps = if block
          Homebrew::InstallSteps::DSL.build(default_base: :staged_path, default_source_base: :staged_path,
                                            default_target_base: :staged_path, &block)
        else
          Homebrew::InstallSteps::DSL.normalise_steps([kwargs[:steps] || steps].flatten.compact)
        end
        artifacts.add(klass.new(cask, steps))
      end
    end

    sig { override.params(method: Symbol, _args: T.anything).returns(T.noreturn) }
    def method_missing(method, *_args)
      raise NoMethodError, "undefined method '#{method}' for Cask '#{token}'"
    end

    sig { override.params(_method_name: T.any(String, Symbol), _include_private: T::Boolean).returns(T::Boolean) }
    def respond_to_missing?(_method_name, _include_private = false)
      false
    end

    # The directory `app`s are installed into.
    #
    # @api public
    sig { returns(T.any(Pathname, String)) }
    def appdir
      return HOMEBREW_CASK_APPDIR_PLACEHOLDER if Cask.generating_hash?

      cask.config.appdir
    end
  end
end
