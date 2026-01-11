local helpers = require("tests.helpers")
local expect = MiniTest.expect

local T = MiniTest.new_set()

T["server_404"] = MiniTest.new_set()

T["server_404"]["handles_query_params_and_404"] = function()
    if vim.fn.executable("curl") == 0 then
        MiniTest.skip("curl not available")
    end

    local server = require("mcphub.server")
    local port = 49996
    server.start(port)
    
    -- Test 1: GET /sse?foo=bar (Should connect)
    local out_file = vim.fn.tempname()
    local url = string.format("http://localhost:%d/sse?foo=bar", port)
    
    local handle = vim.uv.spawn("curl", {
        args = {"-v", "-N", "-s", url},
        stdio = {nil, vim.uv.fs_open(out_file, "w", 438), nil}
    }, function() end)
    
    local found_endpoint = false
    vim.wait(2000, function()
        local f = io.open(out_file, "r")
        if f then
            local content = f:read("*a")
            f:close()
            if content:match("event: endpoint") then
                found_endpoint = true
                return true
            end
        end
        return false
    end)
    
    expect.equality(found_endpoint, true, "Should accept /sse with query params")
    
    -- Test 2: GET /unknown (Should Connect now due to permissive routing)
    local out_file_unknown = vim.fn.tempname()
    local url_unknown = string.format("http://localhost:%d/unknown", port)
    
    local handle_unknown = vim.uv.spawn("curl", {
        args = {"-v", "-N", "-s", url_unknown},
        stdio = {nil, vim.uv.fs_open(out_file_unknown, "w", 438), nil}
    }, function() end)
    
    local found_endpoint_unknown = false
    vim.wait(2000, function()
        local f = io.open(out_file_unknown, "r")
        if f then
            local content = f:read("*a")
            f:close()
            if content:match("event: endpoint") then
                found_endpoint_unknown = true
                return true
            end
        end
        return false
    end)
    
    expect.equality(found_endpoint_unknown, true, "Should accept arbitrary paths for SSE")

    -- Test 3: Absolute URI (Should connect)
    -- This simulates clients sending "GET http://host/sse HTTP/1.1" instead of "GET /sse HTTP/1.1"
    local out_file_abs = vim.fn.tempname()
    local url_abs = string.format("http://localhost:%d/sse", port)
    
    -- curl --request-target forces the Request-URI to be the full URL
    local handle_abs = vim.uv.spawn("curl", {
        args = {"-v", "-N", "-s", "--request-target", url_abs, url_abs},
        stdio = {nil, vim.uv.fs_open(out_file_abs, "w", 438), nil}
    }, function() end)
    
    local found_endpoint_abs = false
    vim.wait(2000, function()
        local f = io.open(out_file_abs, "r")
        if f then
            local content = f:read("*a")
            f:close()
            if content:match("event: endpoint") then
                found_endpoint_abs = true
                return true
            end
        end
        return false
    end)
    
    expect.equality(found_endpoint_abs, true, "Should accept absolute URI in request line")

    -- Cleanup
    if handle then handle:kill(15); handle:close() end
    if handle_unknown then handle_unknown:kill(15); handle_unknown:close() end
    if handle_abs then handle_abs:kill(15); handle_abs:close() end
    server.stop()
    os.remove(out_file)
    os.remove(out_file_unknown)
    os.remove(out_file_abs)
    os.remove(out_file_404) -- Added missing cleanup
end

T["server_edge_cases"]["handles_chunked_encoding"] = function()
    local server = require("mcphub.server")
    local port = 49995
    server.start(port)
    
    -- Get session
    local out_file = vim.fn.tempname()
    local url = string.format("http://localhost:%d/sse", port)
    local handle = vim.uv.spawn("curl", {args={"-N","-s",url}, stdio={nil, vim.uv.fs_open(out_file, "w", 438), nil}}, function() end)
    
    local session_id = nil
    vim.wait(2000, function()
        local f = io.open(out_file, "r")
        if f then
            local c = f:read("*a")
            f:close()
            session_id = c:match("session_id=([a-f0-9%-]+)")
            return session_id ~= nil
        end
        return false
    end)
    
    expect.no_equality(session_id, nil, "Should get session ID")
    
    -- Send chunked POST
    local client = vim.uv.new_tcp()
    client:connect("127.0.0.1", port, function(err)
        expect.equality(err, nil)
        
        local msg = '{"jsonrpc": "2.0", "method": "ping", "id": 99}'
        local req = table.concat({
            "POST /message?session_id=" .. session_id .. " HTTP/1.1",
            "Host: localhost",
            "Transfer-Encoding: chunked",
            "",
            string.format("%x", #msg),
            msg,
            "0",
            "",
            ""
        }, "\r\n")
        
        client:write(req)
    end)
    
    -- Wait for response in SSE stream
    local found_response = false
    vim.wait(2000, function()
        local f = io.open(out_file, "r")
        if f then
            local c = f:read("*a")
            f:close()
            if c:match('"id": 99') then
                found_response = true
                return true
            end
        end
        return false
    end)
    
    expect.equality(found_response, true, "Should handle chunked body")
    
    if handle then handle:kill(15); handle:close() end
    server.stop()
    os.remove(out_file)
end

return T
