local M = {}
local State = require("mcphub.state")
local native = require("mcphub.native")
local log = require("mcphub.utils.log")

local SEP = ":"

--- Get all native tools
function M.get_tools()
    local tools = {}
    for _, server in ipairs(State.server_state.native_servers or {}) do
        if server.status == "connected" then
            for _, tool in ipairs(server.capabilities.tools or {}) do
                -- Resolve description if function
                local desc = tool.description
                if type(desc) == "function" then desc = desc() end
                
                -- Resolve inputSchema if function
                local schema = tool.inputSchema
                if type(schema) == "function" then schema = schema() end
                
                table.insert(tools, {
                    name = server.name .. SEP .. tool.name,
                    description = desc,
                    inputSchema = schema
                })
            end
        end
    end
    return tools
end

--- Get all native resources
function M.get_resources()
    local resources = {}
    for _, server in ipairs(State.server_state.native_servers or {}) do
        if server.status == "connected" then
            for _, res in ipairs(server.capabilities.resources or {}) do
                local desc = res.description
                if type(desc) == "function" then desc = desc() end
                
                table.insert(resources, {
                    uri = res.uri, -- URIs are usually global/unique anyway
                    name = res.name,
                    description = desc,
                    mimeType = res.mimeType
                })
            end
            -- Note: Resource templates are not "listable" in resources/list usually, 
            -- but we could expose them if MCP supports templates listing (it does via resourceTemplates/list)
        end
    end
    return resources
end

--- Get all native prompts
function M.get_prompts()
    local prompts = {}
    for _, server in ipairs(State.server_state.native_servers or {}) do
        if server.status == "connected" then
            for _, prompt in ipairs(server.capabilities.prompts or {}) do
                local desc = prompt.description
                if type(desc) == "function" then desc = desc() end
                
                table.insert(prompts, {
                    name = server.name .. SEP .. prompt.name,
                    description = desc,
                    arguments = prompt.arguments
                })
            end
        end
    end
    return prompts
end

--- Call a native tool
function M.call_tool(full_name, args, callback)
    local server_name, tool_name = full_name:match("^(.-)" .. SEP .. "(.+)$")
    if not server_name then
        return callback(nil, "Invalid tool name format. Expected 'server:tool'")
    end

    local server = native.is_native_server(server_name)
    if not server then
        return callback(nil, "Native server not found: " .. server_name)
    end

    server:call_tool(tool_name, args, {
        callback = function(result, err)
            if err then
                -- MCP expects error in a specific way, but here we pass raw error string
                -- The caller (init.lua) should wrap it in JSON-RPC error
                callback(nil, err)
            else
                -- NativeServer returns { result = { content = ... } }
                -- We need to unwrap it to return { content = ... }
                callback(result.result or result)
            end
        end
    })
end

--- Read a native resource
function M.read_resource(uri, callback)
    -- We need to find which server owns this resource URI
    local found_server = nil
    
    for _, server in ipairs(State.server_state.native_servers or {}) do
        if server.status == "connected" then
            if server:find_matching_resource(uri) then
                found_server = server
                break
            end
        end
    end

    if not found_server then
        return callback(nil, "Resource not found or no server handles it: " .. uri)
    end

    found_server:access_resource(uri, {
        callback = function(result, err)
            if err then
                callback(nil, err)
            else
                -- Unwrap { result = { contents = ... } }
                callback(result.result or result)
            end
        end
    })
end

--- Get a native prompt
function M.get_prompt(full_name, args, callback)
    local server_name, prompt_name = full_name:match("^(.-)" .. SEP .. "(.+)$")
    if not server_name then
        return callback(nil, "Invalid prompt name format. Expected 'server:prompt'")
    end

    local server = native.is_native_server(server_name)
    if not server then
        return callback(nil, "Native server not found: " .. server_name)
    end

    server:get_prompt(prompt_name, args, {
        callback = function(result, err)
            if err then
                callback(nil, err)
            else
                -- Unwrap { result = { messages = ... } }
                callback(result.result or result)
            end
        end
    })
end

--- Handle JSON-RPC Request
function M.handle_request(method, params, on_result)
    local success, result = pcall(function() 
        if method == "initialize" then
            on_result({
                protocolVersion = "2024-11-05",
                capabilities = {
                    tools = vim.empty_dict(),
                    resources = vim.empty_dict(),
                    prompts = vim.empty_dict(),
                    logging = vim.empty_dict()
                },
                serverInfo = {
                    name = "mcphub.nvim-native",
                    version = "1.0.0"
                }
            })
        elseif method == "notifications/initialized" then
            -- No response needed
            on_result(nil)
        elseif method == "tools/list" then
            on_result({ tools = M.get_tools() })
        elseif method == "tools/call" then
            M.call_tool(params.name, params.arguments, on_result)
        elseif method == "resources/list" then
            on_result({ resources = M.get_resources() })
        elseif method == "resources/read" then
            M.read_resource(params.uri, on_result)
        elseif method == "prompts/list" then
            on_result({ prompts = M.get_prompts() })
        elseif method == "prompts/get" then
            M.get_prompt(params.name, params.arguments, on_result)
        elseif method == "ping" then
            on_result(vim.empty_dict())
        else
            -- Unknown method
            log.warn("Unknown method: " .. method)
            -- We should probably throw an error code, but nil is safe for now
             on_result(nil, { code = -32601, message = "Method not found" })
        end
    end)
    
    if not success then
        on_result(nil, { code = -32603, message = "Internal error: " .. tostring(result) })
    end
end

return M
