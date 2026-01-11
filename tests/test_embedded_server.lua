local helpers = require("tests.helpers")
local expect = MiniTest.expect

local T = MiniTest.new_set()

T["embedded_server"] = MiniTest.new_set()

T["embedded_server"]["starts_and_accepts_connections"] = function()
    -- This test uses curl, so verify curl is available
    if vim.fn.executable("curl") == 0 then
        MiniTest.skip("curl not available")
    end

    -- Setup plugin first to ensure state is ready
    helpers.setup_plugin()

    -- Register a native server
    require("mcphub").add_tool("test-server", {
        name = "echo",
        description = "Echoes input",
        inputSchema = {
            type = "object",
            properties = { message = { type = "string" } }
        },
        handler = function(req, res)
            -- Note: native server handler usually uses res:text():send() or similar
            -- But call_tool returns whatever the handler returns if it returns value,
            -- OR whatever res:text():send() does (which updates internal state or returns).
            -- In native/utils/response.lua, send() calls callback.
            -- My mcp.lua uses callback.
            return res:text("Echo: " .. (req.params.message or "")):send()
        end
    })

    local server = require("mcphub.server")
    local port = 49999 -- Use a high port to avoid conflicts
    local url = server.start(port)
    
    expect.equality(url, "http://localhost:" .. port .. "/sse")
    
    -- Test connection using curl (detached)
    local out_file = vim.fn.tempname()
    local out_fd = vim.uv.fs_open(out_file, "w", 438)
    
    local handle
    handle = vim.uv.spawn("curl", {
        args = {"-N", "-s", url},
        stdio = {nil, out_fd, nil}
    }, function() end)
    
    -- Wait for connection to establish and event to arrive
    local found_endpoint = false
    local content = ""
    local session_id = nil
    
    vim.wait(2000, function()
        local f = io.open(out_file, "r")
        if f then
            content = f:read("*a")
            f:close()
            if content:match("event: endpoint") then
                found_endpoint = true
                return true
            end
        end
        return false
    end)
    
    expect.equality(found_endpoint, true, "Should receive endpoint event")
    expect.match(content, "data: /message%?session_id=")
    
    session_id = content:match("session_id=([a-f0-9%-]+)")
    expect.no_equality(session_id, nil)
    
    -- Test POST /message (tools/list)
    local post_url = string.format("http://localhost:%d/message?session_id=%s", port, session_id)
    local data_file = vim.fn.tempname()
    local f_data = io.open(data_file, "w")
    f_data:write('{"jsonrpc": "2.0", "method": "tools/list", "params": {}, "id": 1}')
    f_data:close()
    
    local post_cmd = string.format('curl -s -X POST -H "Content-Type: application/json" -d @%s "%s"', data_file, post_url)
    vim.fn.system(post_cmd)
    
    -- Wait for response in SSE stream
    local found_message = false
    vim.wait(2000, function()
        local f2 = io.open(out_file, "r")
        if f2 then
            content = f2:read("*a")
            f2:close()
            if content:match("event: message") then
                found_message = true
                return true
            end
        end
        return false
    end)
    
    expect.equality(found_message, true, "Should receive message event")
    expect.match(content, '"test%-server:echo"')
    
    -- Test POST /message (tools/call)
    -- Reset output file or just append? SSE stream continues.
    -- We just read new content from file.
    local previous_content_len = #content
    
    local data_file_2 = vim.fn.tempname()
    local f_data_2 = io.open(data_file_2, "w")
    f_data_2:write('{"jsonrpc": "2.0", "method": "tools/call", "params": {"name": "test-server:echo", "arguments": {"message": "hello"}}, "id": 2}')
    f_data_2:close()
    
    local post_cmd_2 = string.format('curl -s -X POST -H "Content-Type: application/json" -d @%s "%s"', data_file_2, post_url)
    vim.fn.system(post_cmd_2)
    
    local found_result = false
    vim.wait(2000, function()
        local f3 = io.open(out_file, "r")
        if f3 then
            local new_content = f3:read("*a")
            f3:close()
            if #new_content > previous_content_len and new_content:match("Echo: hello") then
                found_result = true
                return true
            end
        end
        return false
    end)
    
    expect.equality(found_result, true, "Should receive tool execution result")

    -- Cleanup
    if handle then
        handle:kill(15) -- SIGTERM
        if not handle:is_closing() then handle:close() end
    end
    vim.uv.fs_close(out_fd)
    server.stop()
    os.remove(out_file)
    os.remove(data_file)
    os.remove(data_file_2)
end

return T