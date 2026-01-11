local helpers = require("tests.helpers")
local expect = MiniTest.expect

local T = MiniTest.new_set()

T["server_chunked"] = MiniTest.new_set()

T["server_chunked"]["handles_chunked_encoding"] = function()
    if vim.fn.executable("curl") == 0 then
        MiniTest.skip("curl not available")
    end

    local server = require("mcphub.server")
    local port = 49995
    server.start(port)
    
    -- Establish SSE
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
    
    -- Send Chunked POST
    local post_url = string.format("http://localhost:%d/message?session_id=%s", port, session_id)
    local data_file = vim.fn.tempname()
    local f_data = io.open(data_file, "w")
    f_data:write('{"jsonrpc": "2.0", "method": "ping", "id": 1}')
    f_data:close()
    
    -- Using -H "Transfer-Encoding: chunked" with curl forces chunked encoding
    local post_cmd = string.format('curl -v -s -X POST -H "Transfer-Encoding: chunked" -d @%s "%s"', data_file, post_url)
    vim.fn.system(post_cmd)
    
    -- Wait for response
    local found_response = false
    vim.wait(2000, function()
        local f2 = io.open(out_file, "r")
        if f2 then
            local content = f2:read("*a")
            f2:close()
            -- result for ping is {}
            if content:match('"result":%s*{}') then
                found_response = true
                return true
            end
        end
        return false
    end)
    
    expect.equality(found_response, true, "Should handle chunked request and respond")

    -- Cleanup
    if handle then handle:kill(15); handle:close() end
    server.stop()
    os.remove(out_file)
    os.remove(data_file)
end

return T
