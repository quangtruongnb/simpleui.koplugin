-- webnovel/lib/http.lua — SimpleUI WebNovel module
-- HTTP client using LuaSocket + LuaSec for HTTPS.
local logger = require("logger")
local socket = require("socket")
local ltn12 = require("ltn12")
local http = require("socket.http")
local https = require("ssl.https")
local url_lib = require("socket.url")

local Http = {}

Http.DEFAULT_TIMEOUT = 30
Http.USER_AGENT = "KOReader WebNovel Plugin/1.0"

function Http.request(args)
    local request_url = args.url
    local method = args.method or "GET"
    local headers = args.headers or {}
    local body = args.body
    local timeout = args.timeout or Http.DEFAULT_TIMEOUT
    local cookies = args.cookies

    if not headers["User-Agent"] then
        headers["User-Agent"] = Http.USER_AGENT
    end

    if cookies and next(cookies) then
        local cookie_str = {}
        for k, v in pairs(cookies) do
            table.insert(cookie_str, k .. "=" .. v)
        end
        headers["Cookie"] = table.concat(cookie_str, "; ")
    end

    if body and not headers["Content-Length"] then
        headers["Content-Length"] = #body
    end

    local response_body = {}
    local parsed_url = url_lib.parse(request_url)
    local http_impl = parsed_url.scheme == "https" and https or http

    local request_params = {
        url = request_url,
        method = method,
        headers = headers,
        source = body and ltn12.source.string(body) or nil,
        sink = ltn12.sink.table(response_body),
    }

    http_impl.TIMEOUT = timeout

    local ok, status_code, response_headers = http_impl.request(request_params)

    if not ok then
        logger.warn("Http: Request failed", request_url, status_code)
        return nil, status_code or "Network error"
    end

    local response_cookies = {}
    if response_headers and response_headers["set-cookie"] then
        local set_cookie = response_headers["set-cookie"]
        if type(set_cookie) == "string" then
            set_cookie = {set_cookie}
        end
        for _, cookie in ipairs(set_cookie) do
            local name, value = cookie:match("([^=]+)=([^;]+)")
            if name and value then
                response_cookies[name] = value
            end
        end
    end

    return {
        status = status_code,
        body = table.concat(response_body),
        headers = response_headers,
        cookies = response_cookies,
    }, nil
end

function Http.get(url, headers, cookies)
    return Http.request({
        url = url,
        method = "GET",
        headers = headers,
        cookies = cookies,
    })
end

function Http.post(url, body, headers, cookies)
    headers = headers or {}
    if not headers["Content-Type"] then
        headers["Content-Type"] = "application/x-www-form-urlencoded"
    end
    return Http.request({
        url = url,
        method = "POST",
        body = body,
        headers = headers,
        cookies = cookies,
    })
end

function Http.postJSON(url, data, headers, cookies)
    local JSON = require("json")
    headers = headers or {}
    headers["Content-Type"] = "application/json"
    local body = JSON.encode(data)
    return Http.request({
        url = url,
        method = "POST",
        body = body,
        headers = headers,
        cookies = cookies,
    })
end

function Http.downloadFile(url, filepath, headers, cookies)
    local Storage = require("webnovel/lib/storage")
    local response, err = Http.get(url, headers, cookies)
    if not response then
        return false, err
    end
    if response.status ~= 200 then
        return false, "HTTP " .. tostring(response.status)
    end
    return Storage.writeFile(filepath, response.body), nil
end

return Http
