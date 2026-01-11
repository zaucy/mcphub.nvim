local helpers = require("tests.helpers")
local expect = MiniTest.expect

local T = MiniTest.new_set()

T["server_unwrapping"] = MiniTest.new_set()

T["server_unwrapping"]["unwraps_tool_results"] = function()
    if vim.fn.executable("curl") == 0 then
        MiniTest.skip("curl not available")
    end

    helpers.setup_plugin()

    require("mcphub").add_tool("test-unwrap", {
        name = "echo",
        description = "Echoes input",
        handler = function(req, res)
            return res:text("unwrapped"):send()
        end
    })

    local server = require("mcphub.server")
    local port = 49993
    server.start(port)
    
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
    
    local post_url = string.format("http://localhost:%d/message?session_id=%s", port, session_id)
    local data_file = vim.fn.tempname()
    local f_data = io.open(data_file, "w")
    f_data:write('{"jsonrpc": "2.0", "method": "tools/call", "params": {"name": "test-unwrap:echo", "arguments": {}}, "id": 1}')
    f_data:close()
    
    vim.fn.system(string.format('curl -s -X POST -H "Content-Type: application/json" -d @%s "%s"', data_file, post_url))
    
    local response_json = nil
    vim.wait(2000, function()
        local f2 = io.open(out_file, "r")
        if f2 then
            local content = f2:read("*a")
            f2:close()
            -- Find line with result and unwrapped string
            for line in content:gmatch("data: ({.-})\n") do
                if line:match("unwrapped") then
                    local ok, res = pcall(vim.json.decode, line)
                    if ok then
                        response_json = res
                        return true
                    end
                end
            end
        end
        return false
    end)
    
    expect.no_equality(response_json, nil, "Should receive response")
    
    -- Check structure: result.content should exist, result.result should NOT
    expect.no_equality(response_json.result.content, nil, "result.content should exist")
    expect.equality(response_json.result.result, nil, "result.result should NOT exist")
    
    -- Cleanup
    if handle then handle:kill(15); handle:close() end
    server.stop()
    os.remove(out_file)
    os.remove(data_file)
end

return T
