# typed: strict
# frozen_string_literal: true

module OS
  module Linux
    module Bundle
      module Skipper
        module ClassMethods
          extend T::Helpers

          requires_ancestor { T.class_of(Homebrew::Bundle::Skipper) }

          sig { params(entry: Homebrew::Bundle::Dsl::Entry).returns(T.nilable(String)) }
          def unsupported_reason(entry)
            return "requires WSL" if entry.type == :winget && !OS.wsl?
            return "requires macOS" if requires_macos?(entry)

            super
          end
        end
      end
    end
  end
end

Homebrew::Bundle::Skipper.singleton_class.prepend(OS::Linux::Bundle::Skipper::ClassMethods)
