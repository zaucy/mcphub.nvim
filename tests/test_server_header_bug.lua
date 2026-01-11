local helpers = require("tests.helpers")
local expect = MiniTest.expect

local T = MiniTest.new_set()

T["server_header_bug"] = MiniTest.new_set()

T["server_header_bug"]["parses_last_header_correctly"] = function()
    local server = require("mcphub.server")
    local port = 49994
    server.start(port)
    
    -- 1. Establish SSE to get session ID
    local sse_client = vim.uv.new_tcp()
    local session_id = nil
    local sse_done = false
    
    sse_client:connect("127.0.0.1", port, function(err)
        expect.equality(err, nil)
        sse_client:write("GET /sse HTTP/1.1\r\nHost: localhost\r\n\r\n")
        sse_client:read_start(function(err, chunk)
            if chunk then
                local id = chunk:match("session_id=([a-f0-9%-]+)")
                if id then
                    session_id = id
                    sse_done = true
                end
            end
        end)
    end)
    
    vim.wait(2000, function() return sse_done end)
    expect.no_equality(session_id, nil, "Failed to get session ID")
    
    -- 2. Send POST with Content-Length as last header
    local client = vim.uv.new_tcp()
    local response = ""
    local done = false
    
    client:connect("127.0.0.1", port, function(err)
        expect.equality(err, nil)
        
        -- Request with Content-Length as last header
        local req = table.concat({
            "POST /message?session_id= .. session_id .. " HTTP/1.1",
            "Host: localhost",
            "Content-Type: application/json",
            "Content-Length: 2", -- Length of {}
            "",
            "{}"
        }, "\r\n")
        
        client:write(req)
        
        client:read_start(function(err, chunk)
            if chunk then
                response = response .. chunk
                if response:match("HTTP/1.1 202") or response:match("HTTP/1.1 400") then
                    done = true
                    client:close()
                end
            end
        end)
    end)
    
    vim.wait(2000, function() return done end)
    
    -- If last header is ignored, Content-Length is 0, body is empty, JSON decode fails -> 400
    -- If fixed, Content-Length is 2, body is "{}", JSON decode works -> 202
    expect.match(response, "HTTP/1.1 202")
    
    if not sse_client:is_closing() then sse_client:close() end
    server.stop()
end

return T