# typed: strict
# frozen_string_literal: true

module Homebrew
  class McpServer
    sig { params(request: T::Hash[String, T.untyped]).returns(T.nilable(T::Hash[Symbol, T.anything])) }
    def handle_request(request)
      id = request["id"]
      return if id.nil?
      return respond_error(nil, INVALID_REQUEST_CODE, "Invalid request") if !id.is_a?(Numeric) && !id.is_a?(String)

      params = request["params"] || {}
      return respond_error(id, INVALID_PARAMS_CODE, "Invalid params") unless params.is_a?(Hash)

      case request["method"]
      when "initialize"
        requested_version = params["protocolVersion"]
        protocol_version = if SUPPORTED_PROTOCOL_VERSIONS.include?(requested_version)
          requested_version
        else
          MCP_PROTOCOL_VERSION
        end
        respond_result(id, {
          protocolVersion: protocol_version,
          capabilities:    {
            tools:     { listChanged: false },
            prompts:   {},
            resources: {},
            logging:   {},
          },
          serverInfo:      SERVER_INFO,
        })
      when "resources/list"
        respond_result(id, { resources: [] })
      when "resources/templates/list"
        respond_result(id, { resourceTemplates: [] })
      when "prompts/list"
        respond_result(id, { prompts: [] })
      when "ping"
        respond_result(id)
      when "logging/setLevel"
        @debug_logging = params["level"] == "debug"
        respond_result(id)
      when "notifications/initialized", "notifications/cancelled"
        respond_result
      when "tools/list"
        respond_result(id, { tools: TOOLS.values })
      when "tools/call"
        respond_to_tools_call(id, params)
      else
        respond_error(id, METHOD_NOT_FOUND_CODE, "Method not found")
      end
    end

    sig {
      params(id:     T.nilable(T.any(Numeric, String)),
             result: T::Hash[Symbol, T.anything]).returns(T.nilable(T::Hash[Symbol, T.anything]))
    }
    def respond_result(id = nil, result = {})
      return if id.nil?

      { jsonrpc: JSON_RPC_VERSION, id:, result: }
    end

    sig { params(text: String, error: T::Boolean).returns(T::Hash[Symbol, T.anything]) }
    def tool_result(text, error:)
      { content: [{ type: "text", text: }], isError: error }
    end

    sig {
      params(id:      T.nilable(T.any(Numeric, String)),
             code:    Integer,
             message: String).returns(T::Hash[Symbol, T.anything])
    }
    def respond_error(id, code, message)
      { jsonrpc: JSON_RPC_VERSION, id:, error: { code:, message: } }
    end
  end
end
