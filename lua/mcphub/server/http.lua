local M = {}

--- Parse chunked body from buffer starting at position
---@param buffer string
---@param start_pos number
---@return string|nil body Parsed body or nil if incomplete
---@return number|nil new_pos Position after body or nil if incomplete
local function parse_chunked_body(buffer, start_pos)
    local body_parts = {}
    local pos = start_pos
    
    while true do
        -- Find end of size line
        local size_end_start, size_end_finish = buffer:find("\r\n", pos)
        if not size_end_start then return nil, nil end -- Incomplete size line
        
        local size_hex = buffer:sub(pos, size_end_start - 1)
        -- Handle optional chunk extension (separated by ;)
        size_hex = size_hex:match("^([^;]+)")
        local size = tonumber(size_hex, 16)
        if not size then return nil, nil end -- Invalid size format?
        
        pos = size_end_finish + 1
        
        if size == 0 then
            -- Last chunk. Consume optional trailers and final CRLF
            -- If we have trailers, we need to find the empty line ending them.
            -- Check if next bytes are \r\n (end of chunked block, no trailers)
            if buffer:sub(pos, pos + 1) == "\r\n" then
                return table.concat(body_parts), pos + 2
            end
            
            -- Has trailers, search for \r\n\r\n
            local trailer_end, trailer_end_fin = buffer:find("\r\n\r\n", pos)
            if not trailer_end then return nil, nil end
            return table.concat(body_parts), trailer_end_fin + 1
        end
        
        -- Check if we have enough data for this chunk + CRLF
        if #buffer < pos + size + 2 then return nil, nil end -- Wait for more data
        
        local chunk_data = buffer:sub(pos, pos + size - 1)
        table.insert(body_parts, chunk_data)
        
        pos = pos + size + 2 -- Skip data + \r\n
    end
end

--- Parse HTTP request from buffer
---@param chunk string New data chunk
---@param buffer string Existing buffer
---@return table|nil request Parsed request or nil if incomplete
---@return string buffer Updated buffer
function M.parse_request(chunk, buffer)
    buffer = buffer .. (chunk or "")
    
    -- Check for header end
    local header_end_start, header_end_finish = buffer:find("\r\n\r\n")
    if not header_end_start then
        return nil, buffer -- Keep buffering
    end
    
    local headers_raw = buffer:sub(1, header_end_start - 1)
    
    -- Parse start line
    local start_line_end = headers_raw:find("\r\n")
    if not start_line_end then return nil, buffer end
    
    local start_line = headers_raw:sub(1, start_line_end - 1)
    local method, url, proto = start_line:match("^(%w+)%s+(%S+)%s+(HTTP/%d.%d)$")
    
    if not method then 
        -- Invalid request, maybe flush buffer?
        return nil, "" 
    end
    
    -- Parse headers
    local headers = {}
    local headers_content = headers_raw:sub(start_line_end + 2) .. "\r\n"
    for line in headers_content:gmatch("(.-)\r\n") do
        local k, v = line:match("^(.-):%s*(.+)$")
        if k then headers[k:lower()] = v end
    end
    
    local body = ""
    local body_start = header_end_finish + 1
    local leftover = ""
    
    -- Check for chunked encoding
    local transfer_encoding = headers["transfer-encoding"]
    if transfer_encoding and transfer_encoding:lower():find("chunked") then
        local parsed_body, new_pos = parse_chunked_body(buffer, body_start)
        if not parsed_body then
            return nil, buffer -- Wait for more chunks
        end
        body = parsed_body
        leftover = buffer:sub(new_pos)
    else
        -- Standard Content-Length
        local content_length = tonumber(headers["content-length"] or "0")
        local current_body_len = #buffer - body_start + 1
        
        if current_body_len < content_length then
            return nil, buffer -- Wait for more body
        end
        
        body = buffer:sub(body_start, body_start + content_length - 1)
        leftover = buffer:sub(body_start + content_length)
    end
    
    return {
        method = method,
        url = url,
        headers = headers,
        body = body
    }, leftover
end

function M.format_response(status, body, headers)
    local status_map = {
        [200] = "OK",
        [202] = "Accepted",
        [204] = "No Content",
        [400] = "Bad Request",
        [404] = "Not Found",
        [405] = "Method Not Allowed",
        [500] = "Internal Server Error"
    }
    
    local lines = {
        string.format("HTTP/1.1 %d %s", status, status_map[status] or "Unknown"),
        string.format("Content-Length: %d", #body),
        "Access-Control-Allow-Origin: *",
        "Connection: keep-alive" 
    }
    
    for k, v in pairs(headers or {}) do
        table.insert(lines, string.format("%s: %s", k, v))
    end
    
    table.insert(lines, "")
    table.insert(lines, body)
    
    return table.concat(lines, "\r\n")
end

function M.format_sse_header()
    return table.concat({
        "HTTP/1.1 200 OK",
        "Content-Type: text/event-stream",
        "Cache-Control: no-cache",
        "Connection: keep-alive",
        "Access-Control-Allow-Origin: *",
        "",
        ""
    }, "\r\n")
end

function M.format_sse_event(event, data)
    local lines = {}
    if event then
        table.insert(lines, "event: " .. event)
    end
    if data then
        table.insert(lines, "data: " .. data)
    end
    table.insert(lines, "") -- Extra newline for SSE block end
    
    return table.concat(lines, "\n") .. "\n"
end

return M