local helpers = require("tests.helpers")
local expect = MiniTest.expect

local T = MiniTest.new_set()

T["server_types"] = MiniTest.new_set()

T["server_types"]["initialize_returns_objects"] = function()
    if vim.fn.executable("curl") == 0 then
        MiniTest.skip("curl not available")
    end

    local server = require("mcphub.server")
    local port = 49994
    server.start(port)
    
    -- Connect and get session
    local out_file = vim.fn.tempname()
    local url = string.format("http://localhost:%d/sse", port)
    
    local handle = vim.uv.spawn("curl", {
        args = {"-N", "-s", url},
        stdio = {nil, vim.uv.fs_open(out_file, "w", 438), nil}
    }, function() end)
    
    local session_id = nil
    vim.wait(2000, function()
        local f = io.open(out_file, "r")
        if f then
            local content = f:read("*a")
            f:close()
            session_id = content:match("session_id=([a-f0-9%-]+)")
            return session_id ~= nil
        end
        return false
    end)
    
    expect.no_equality(session_id, nil, "Should get session ID")
    
    -- Send initialize
    local post_url = string.format("http://localhost:%d/message?session_id=%s", port, session_id)
    local data_file = vim.fn.tempname()
    local f_data = io.open(data_file, "w")
    f_data:write('{"jsonrpc": "2.0", "method": "initialize", "params": {"protocolVersion": "2024-11-05", "capabilities": {}, "clientInfo": {"name": "test", "version": "1.0"}}, "id": 1}')
    f_data:close()
    
    vim.fn.system(string.format('curl -s -X POST -H "Content-Type: application/json" -d @%s "%s"', data_file, post_url))
    
    -- Wait for response
    local content = ""
    vim.wait(2000, function()
        local f2 = io.open(out_file, "r")
        if f2 then
            content = f2:read("*a")
            f2:close()
            return content:match('"jsonrpc"') and content:match('"result"')
        end
        return false
    end)
    
    -- Verify JSON structure in string form (to ensure {} vs [])
    -- We expect "tools":{} not "tools":[]
    
    -- Note: whitespace might vary, so remove it for checking or match loosely
    local clean_content = content:gsub("%s+", "")
    expect.match(clean_content, '"tools":{}')
    expect.match(clean_content, '"resources":{}')
    expect.match(clean_content, '"prompts":{}')
    expect.match(clean_content, '"logging":{}')
    
    -- Cleanup
    if handle then handle:kill(15); handle:close() end
    server.stop()
    os.remove(out_file)
    os.remove(data_file)
end

return T
