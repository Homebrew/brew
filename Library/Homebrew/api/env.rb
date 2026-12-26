# typed: strict
# frozen_string_literal: true

require "utils/shell"

module Homebrew
  module API
    sig { type_parameters(:U).params(block: T.proc.returns(T.type_parameter(:U))).returns(T.type_parameter(:U)) }
    def self.with_no_api_env(&block)
      return yield if Homebrew::EnvConfig.no_install_from_api?

      Utils::Shell.with_env(HOMEBREW_NO_INSTALL_FROM_API:                   "1",
                            HOMEBREW_AUTOMATICALLY_SET_NO_INSTALL_FROM_API: "1", &block)
    end

    # When allowed, undo a surrounding with_no_api_env but respect an explicit API opt-out.
    sig {
      type_parameters(:U).params(allow_api: T::Boolean, block: T.proc.returns(T.type_parameter(:U)))
                         .returns(T.type_parameter(:U))
    }
    def self.with_api_env(allow_api:, &block)
      return with_no_api_env(&block) unless allow_api
      return yield unless Homebrew::EnvConfig.automatically_set_no_install_from_api?

      Utils::Shell.with_env(HOMEBREW_NO_INSTALL_FROM_API:                   nil,
                            HOMEBREW_AUTOMATICALLY_SET_NO_INSTALL_FROM_API: nil, &block)
    end

    sig {
      type_parameters(:U).params(
        condition: T::Boolean,
        block:     T.proc.returns(T.type_parameter(:U)),
      ).returns(T.type_parameter(:U))
    }
    def self.with_no_api_env_if_needed(condition, &block)
      return yield unless condition

      with_no_api_env(&block)
    end
  end
end
