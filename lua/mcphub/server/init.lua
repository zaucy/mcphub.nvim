local M = {}
local http = require("mcphub.server.http")
local mcp = require("mcphub.server.mcp")
local log = require("mcphub.utils.log")

local server = nil
local sessions = {} -- session_id -> client_handle

local function generate_uuid()
    local template = "xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx"
    return string.gsub(template, "[xy]", function(c)
        local v = (c == "x") and math.random(0, 0xf) or math.random(8, 0xb)
        return string.format("%x", v)
    end)
end

function M.is_running()
    return server ~= nil
end

function M.start(port)
    port = port or 4000
    if server then
        M.stop()
    end
    
    server = vim.uv.new_tcp()
    
    -- Try to bind with retries
    local max_retries = 10
    local bound_port = port
    local success = false
    
    for i = 0, max_retries do
        bound_port = port + i
        local ok, err = pcall(function() 
            server:bind("127.0.0.1", bound_port) 
        end)
        
        if ok then
            success = true
            break
        else
            -- If bind fails, we might need to recreate the handle depending on libuv version/behavior,
            -- but typically bind throws if address in use.
            -- Actually, pcall catches the lua error from bind.
            -- Let's try to proceed. Ideally we should verify the error is EADDRINUSE.
        end
    end
    
    if not success then
        vim.notify("MCP Native Server failed to bind to ports " .. port .. "-" .. (port + max_retries), vim.log.levels.ERROR)
        server:close()
        server = nil
        return nil
    end
    
    server:listen(128, function(err)
        if err then
            log.error("MCP Native Server listen error: " .. tostring(err))
            return
        end
        local client = vim.uv.new_tcp()
        server:accept(client)
        
        local buffer = ""
        
        client:read_start(function(read_err, chunk)
            if read_err or not chunk then
                client:close()
                -- Cleanup sessions if this was an SSE client
                for id, handle in pairs(sessions) do
                    if handle == client then
                        sessions[id] = nil
                        log.debug("SSE Session closed: " .. id)
                        break
                    end
                end
                return
            end
            
            local req, leftover = http.parse_request(chunk, buffer)
            
            while req do
                local current_req = req
                buffer = leftover
                -- Process request in main loop
                vim.schedule(function()
                    M.handle_request(client, current_req)
                end)
                
                -- Check for pipelined requests
                req, leftover = http.parse_request("", buffer)
            end
            buffer = leftover
        end)
    end)
    
    local url = "http://localhost:" .. bound_port .. "/sse"
    vim.notify("MCP Native Server started at " .. url, vim.log.levels.INFO)
    return url
end

function M.handle_request(client, req)
    -- Sanitize URL (handle absolute URIs)
    local raw_url = req.url
    if raw_url:match("^https?://") then
        raw_url = raw_url:gsub("^https?://[^/]+", "")
        if raw_url == "" then raw_url = "/" end
    end

    -- Extract path from URL (remove query string)
    local path = raw_url:match("^([^?]+)") or raw_url

    -- Allow any GET request path to act as SSE endpoint
    -- This fixes issues where clients might be configured with paths like /mcp or /
    if req.method == "GET" then
        -- SSE Connection
        local session_id = generate_uuid()
        sessions[session_id] = client
        
        -- Send Headers
        client:write(http.format_sse_header())
        
        -- Send Endpoint Event
        local endpoint = string.format("/message?session_id=%s", session_id)
        client:write(http.format_sse_event("endpoint", endpoint))
        
        log.info("New SSE Session: " .. session_id .. " on path: " .. path)
        
    elseif req.method == "POST" and (path == "/message" or path == "/message/") then
        local session_id = req.url:match("session_id=([^&]+)")
        if not session_id or not sessions[session_id] then
            client:write(http.format_response(400, "Invalid Session ID"))
            client:close()
            return
        end
        
        -- Parse JSON-RPC
        local ok, json_rpc = pcall(vim.json.decode, req.body)
        if not ok then
            log.error(string.format("MCP Server: Invalid JSON in POST body.\nHeaders: %s\nBody Len: %d\nBody: %s", 
                vim.inspect(req.headers), 
                #(req.body or ""),
                req.body == "" and "(empty)" or req.body))
            client:write(http.format_response(400, "Invalid JSON"))
            client:close()
            return
        end
        
        -- Ack the POST immediately
        client:write(http.format_response(202, "Accepted"))
        client:close() -- Close the POST connection
        
        -- Handle MCP
        mcp.handle_request(json_rpc.method, json_rpc.params, function(result, err)
            local response
            if err then
                response = {
                    jsonrpc = "2.0",
                    id = json_rpc.id,
                    error = err -- Expects {code, message}
                }
            else
                response = {
                    jsonrpc = "2.0",
                    id = json_rpc.id,
                    result = result
                }
            end
            
            local sse_client = sessions[session_id]
            if sse_client and not sse_client:is_closing() then
                local data = vim.json.encode(response)
                sse_client:write(http.format_sse_event("message", data))
            else
                log.warn("SSE Client disconnected before response could be sent")
            end
        end)
        
    else
        log.warn("MCP Server 404: " .. req.method .. " " .. req.url)
        client:write(http.format_response(404, "Not Found: " .. req.url))
        client:close()
    end
end

function M.stop()
    if server then
        server:close()
        server = nil
    end
    for _, client in pairs(sessions) do
        if not client:is_closing() then client:close() end
    end
    sessions = {}
    vim.notify("MCP Native Server stopped", vim.log.levels.INFO)
end

return M
