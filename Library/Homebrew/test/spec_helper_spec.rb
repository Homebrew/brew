# typed: strict
# frozen_string_literal: true

RSpec.describe T::Configuration do
  describe "::inline_type_error_handler" do
    it "raises a failed `T.let` check of an `Array`" do
      error = TypeError.new("T.let: Expected type T::Array[Integer], got T::Array[String]")
      expect { described_class.inline_type_error_handler(error, value: ["a"], type: T::Array[Integer]) }
        .to raise_error(error)
    end

    it "raises a failed `T.let` check of an `Array` as a `Set`" do
      error = TypeError.new("T.let: Expected type T::Set[String], got T::Array[String]")
      expect { described_class.inline_type_error_handler(error, value: ["a"], type: T::Set[String]) }
        .to raise_error(error)
    end

    it "raises a failed `T.let` check of a nested `Array` that includes a double" do
      error = TypeError.new("T.let: Expected type T::Array[T::Array[Pathname]], " \
                            "got T::Array[T::Array[T.any(RSpec::Mocks::InstanceVerifyingDouble, String)]]")
      value = [[instance_double(Pathname), "x"]]
      type = T::Array[T::Array[Pathname]]
      expect { described_class.inline_type_error_handler(error, value:, type:) }.to raise_error(error)
    end

    it "skips a failed `T.let` check of nested `Array`s of doubles" do
      error = TypeError.new("T.let: Expected type T::Array[T::Array[Pathname]], " \
                            "got T::Array[T::Array[RSpec::Mocks::InstanceVerifyingDouble]]")
      value = [[instance_double(Pathname)]]
      type = T::Array[T::Array[Pathname]]
      expect { described_class.inline_type_error_handler(error, value:, type:) }.not_to raise_error
    end
  end

  describe "::call_validation_error_handler" do
    it "raises a failed sig check of a `Hash` that includes a double" do
      message = "Parameter 'paths': Expected type T::Hash[Symbol, Pathname], " \
                "got T::Hash[Symbol, T.any(RSpec::Mocks::InstanceVerifyingDouble, String)]"
      value = { a: instance_double(Pathname), b: "x" }
      type = T::Hash[Symbol, Pathname]
      expect { described_class.call_validation_error_handler(nil, pretty_message: message, value:, type:) }
        .to raise_error(TypeError, message)
    end

    it "skips a failed sig check of a `Hash` keyed by doubles that stub `is_a?`" do
      message = "Return value: Expected type T::Hash[Pathname, String], " \
                "got T::Hash[RSpec::Mocks::InstanceVerifyingDouble, String]"
      key = instance_double(Pathname)
      allow(key).to receive(:is_a?).with(String).and_return(false)
      value = { key => "x" }
      type = T::Hash[Pathname, String]
      expect { described_class.call_validation_error_handler(nil, pretty_message: message, value:, type:) }
        .not_to raise_error
    end

    it "skips a failed sig check of a tuple that includes a double" do
      message = "Return value: Expected type [String, Process::Status], " \
                "got type [String, RSpec::Mocks::InstanceVerifyingDouble]"
      value = ["x", instance_double(Process::Status)]
      type = T::Utils.coerce([String, Process::Status])
      expect { described_class.call_validation_error_handler(nil, pretty_message: message, value:, type:) }
        .not_to raise_error
    end

    it "skips a failed sig check of optional shapes of doubles" do
      message = "Return value: Expected type T::Array[T.nilable({status: Process::Status})], " \
                "got T::Array[T::Hash[Symbol, RSpec::Mocks::InstanceVerifyingDouble]]"
      value = [{ status: instance_double(Process::Status) }]
      type = T::Array[T.nilable({ status: Process::Status })]
      expect { described_class.call_validation_error_handler(nil, pretty_message: message, value:, type:) }
        .not_to raise_error
    end
  end
end
