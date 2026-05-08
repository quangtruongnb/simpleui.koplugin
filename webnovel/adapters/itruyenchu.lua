-- webnovel/adapters/itruyenchu.lua — SimpleUI WebNovel module
local Http = require("webnovel/lib/http")
local logger = require("logger")
local AuthManager = require("webnovel/lib/authmanager")

local BASE_URL = "https://itruyenchu.org"
local API_BASE = "https://api.ngoctieucac.link"
local CHAPTERS_CDN = "https://assets.ngoctieucac.link/chapters"

local Adapter = {
    id = "itruyenchu",
    name = "iTruyenChu",
    url = BASE_URL,
    language = "vi",
    requires_auth = true,
    version = "1.0.0",

    rate_limit = {
        requests_per_minute = 30,
        delay_between_chapters_ms = 1000,
    },
}

function Adapter:login(username, password)
    logger.info("itruyenchu: login email=", username)

    local ok_json, JSON = pcall(require, "json")
    if not ok_json then
        return { success = false, error_message = "json module not available" }
    end

    local payload = JSON.encode({
        email = username,
        password = password,
        rememberMe = true,
    })

    local response, err = Http.post(API_BASE .. "/auth/login", payload, {
        ["Content-Type"] = "application/json",
        ["Origin"] = BASE_URL,
        ["Referer"] = BASE_URL .. "/",
    })

    if not response or response.status ~= 200 then
        local msg = "HTTP " .. tostring(response and response.status or err)
        logger.err("itruyenchu: login failed", msg)
        return { success = false, error_message = msg }
    end

    local ok2, data = pcall(JSON.decode, response.body)
    if not ok2 or not data or not data.accessToken then
        logger.err("itruyenchu: login parse failed", data)
        return { success = false, error_message = "Invalid response" }
    end

    -- Use premiumUntil as session expiry; fall back to 30 days from now
    local expires_at = (data.user and data.user.premiumUntil) or nil
    if not expires_at then
        local t = os.time() + 30 * 24 * 3600
        expires_at = os.date("!%Y-%m-%dT%H:%M:%SZ", t)
    end

    logger.info("itruyenchu: login ok, expires_at=", expires_at)
    return {
        success = true,
        session_type = "jwt",
        session_data = { access_token = data.accessToken },
        expires_at = expires_at,
        username = username,
    }
end

-- Decompress gzip data. Tries three methods in order:
-- 1. zlib Lua binding (if available)
-- 2. LuaJIT ffi + libz
-- 3. system gunzip via io.popen (writing to a temp file)
local _zlib_loaded = false
local _zlib_lib = nil

local function gunzip(data)
    -- Method 1: require("zlib") binding
    local ok, zlib = pcall(require, "zlib")
    if ok and zlib and zlib.inflate then
        logger.info("itruyenchu: gunzip method 1 (zlib binding)")
        local ok2, result = pcall(function()
            local inflate = zlib.inflate()
            local out, _, _ = inflate(data)
            return out
        end)
        if ok2 and result then
            logger.info("itruyenchu: gunzip method 1 ok, bytes=", #result)
            return result
        end
        logger.info("itruyenchu: gunzip method 1 failed")
    end

    -- Method 2: LuaJIT ffi with libz
    local ffi_ok, ffi = pcall(require, "ffi")
    if ffi_ok then
        if not _zlib_loaded then
            local lib_ok
            lib_ok, _zlib_lib = pcall(ffi.load, "z")
            if not lib_ok then
                lib_ok, _zlib_lib = pcall(ffi.load, "libz.so.1")
            end
            if lib_ok and _zlib_lib then
                logger.info("itruyenchu: gunzip loaded libz via ffi")
                pcall(ffi.cdef, [[
                    typedef struct {
                        const char *next_in;
                        unsigned int avail_in;
                        unsigned long total_in;
                        char *next_out;
                        unsigned int avail_out;
                        unsigned long total_out;
                        const char *msg;
                        void *state;
                        void *zalloc;
                        void *zfree;
                        void *opaque;
                        int data_type;
                        unsigned long adler;
                        unsigned long reserved;
                    } z_stream_itc;
                    int inflateInit2_(z_stream_itc*, int, const char*, int);
                    int inflate(z_stream_itc*, int);
                    int inflateEnd(z_stream_itc*);
                    const char *zlibVersion(void);
                ]])
            else
                logger.info("itruyenchu: gunzip ffi libz load failed")
            end
            _zlib_loaded = true
        end

        if _zlib_lib then
            logger.info("itruyenchu: gunzip method 2 (ffi+libz), input bytes=", #data)
            local Z_OK, Z_STREAM_END, Z_NO_FLUSH = 0, 1, 0
            local CHUNK = 65536
            -- windowBits=47 means auto-detect gzip/zlib (15+32)
            local stream = ffi.new("z_stream_itc")
            local zlib_ver = ffi.string(_zlib_lib.zlibVersion())
            local ret = _zlib_lib.inflateInit2_(stream, 47, zlib_ver, ffi.sizeof("z_stream_itc"))
            if ret == Z_OK then
                stream.next_in = ffi.cast("const char*", data)
                stream.avail_in = #data
                local chunks = {}
                local buf = ffi.new("char[?]", CHUNK)
                repeat
                    stream.next_out = buf
                    stream.avail_out = CHUNK
                    ret = _zlib_lib.inflate(stream, Z_NO_FLUSH)
                    local produced = CHUNK - stream.avail_out
                    if produced > 0 then
                        table.insert(chunks, ffi.string(buf, produced))
                    end
                until ret == Z_STREAM_END or ret ~= Z_OK
                _zlib_lib.inflateEnd(stream)
                if ret == Z_STREAM_END then
                    local out = table.concat(chunks)
                    logger.info("itruyenchu: gunzip method 2 ok, bytes=", #out)
                    return out
                end
                logger.info("itruyenchu: gunzip method 2 inflate ended with ret=", ret)
            else
                logger.info("itruyenchu: gunzip method 2 inflateInit2_ failed ret=", ret)
            end
        end
    else
        logger.info("itruyenchu: gunzip ffi not available")
    end

    -- Method 3: system gunzip via temp file
    logger.info("itruyenchu: gunzip method 3 (popen), input bytes=", #data)
    local tmp = os.tmpname() .. ".gz"
    local f = io.open(tmp, "wb")
    if f then
        f:write(data)
        f:close()
        local pipe = io.popen("gunzip -c " .. tmp .. " 2>/dev/null")
        if pipe then
            local result = pipe:read("*a")
            pipe:close()
            os.remove(tmp)
            if result and result ~= "" then
                logger.info("itruyenchu: gunzip method 3 ok, bytes=", #result)
                return result
            end
        end
        os.remove(tmp)
    end

    logger.warn("itruyenchu: gunzip all methods failed")
    return nil
end

local function encodeURI(str)
    return str:gsub("[^%w%-%.%_%~ ]", function(c)
        return string.format("%%%02X", string.byte(c))
    end):gsub(" ", "+")
end

local function stripHTML(html)
    if not html then return "" end
    return html
        :gsub("<!%-%-.-%-%->", "")
        :gsub("<[^>]+>", "")
        :gsub("&amp;", "&")
        :gsub("&lt;", "<")
        :gsub("&gt;", ">")
        :gsub("&quot;", '"')
        :gsub("&#39;", "'")
        :gsub("&nbsp;", " ")
        :gsub("%s+", " ")
        :match("^%s*(.-)%s*$")
end

local function toSlug(url_or_id)
    return url_or_id:match("/truyen/([^/?#]+)") or url_or_id
end

local function fetchPage(url)
    logger.info("itruyenchu: fetchPage", url)
    local response, err = Http.get(url, {
        ["Accept"] = "text/html,application/xhtml+xml",
        ["Accept-Language"] = "vi-VN,vi;q=0.9,en;q=0.8",
    })
    if not response or response.status ~= 200 then
        logger.warn("itruyenchu: fetchPage failed", url, err or (response and response.status))
        return nil, err or ("HTTP " .. tostring(response and response.status))
    end
    logger.info("itruyenchu: fetchPage ok, bytes=", #response.body)
    return response.body, nil
end

-- Fetch and decompress the gzipped chapter list JSON from the CDN
-- Returns table {["1"] = {title=...}, ["2"] = {title=...}, ...} or nil
local function fetchChapterIndex(slug)
    local url = CHAPTERS_CDN .. "/" .. slug .. ".json.gz"
    logger.info("itruyenchu: fetchChapterIndex", url)
    local response, err = Http.get(url, {
        ["Accept-Encoding"] = "identity",
    })
    if not response or response.status ~= 200 then
        logger.warn("itruyenchu: fetchChapterIndex failed", err)
        return nil
    end
    local decompressed = gunzip(response.body)
    if not decompressed then
        logger.warn("itruyenchu: failed to decompress chapter index for", slug)
        return nil
    end
    local ok, JSON = pcall(require, "json")
    if not ok then
        logger.warn("itruyenchu: json module not available")
        return nil
    end
    local ok2, data = pcall(JSON.decode, decompressed)
    if not ok2 then
        logger.warn("itruyenchu: failed to parse chapter index JSON")
        return nil
    end
    -- Count entries for debug
    local count = 0
    for _ in pairs(data) do count = count + 1 end
    logger.info("itruyenchu: fetchChapterIndex parsed entries=", count)
    return data
end

-- Fetch full chapter text via the content API + S3.
-- Returns plain-text string on success, nil on any failure.
-- Requires a valid JWT access_token.
local function fetchChapterFromAPI(slug, chapter_num, token)
    local api_url = API_BASE .. "/chapters/" .. slug .. "/content/" .. tostring(chapter_num) .. "?platform=web"
    logger.debug("itruyenchu: fetchChapterFromAPI", api_url)

    local response, err = Http.get(api_url, {
        ["Authorization"] = "Bearer " .. token,
        ["Referer"] = BASE_URL .. "/",
    })

    if not response or response.status ~= 200 then
        logger.err("itruyenchu: content API failed", err or (response and response.status))
        return nil
    end

    -- Response body may be the string "Not Authorized!" (not JSON)
    if response.body == '"Not Authorized!"' or response.body == "Not Authorized!" then
        logger.err("itruyenchu: content API not authorized")
        return nil
    end

    local ok_json, JSON = pcall(require, "json")
    if not ok_json then return nil end

    local ok2, data = pcall(JSON.decode, response.body)
    if not ok2 or not data or not data.content then
        logger.err("itruyenchu: content API parse failed, body=", response.body:sub(1, 80))
        return nil
    end

    local s3_url = data.content
    logger.debug("itruyenchu: fetching S3 url")

    local s3_resp, s3_err = Http.get(s3_url, {})
    if not s3_resp or s3_resp.status ~= 200 then
        logger.err("itruyenchu: S3 fetch failed", s3_err or (s3_resp and s3_resp.status))
        return nil
    end

    -- S3 returns XML error for free chapters (NoSuchKey)
    if s3_resp.body:find("<Error>", 1, true) then
        logger.info("itruyenchu: S3 NoSuchKey (free chapter), will use HTML fallback")
        return nil
    end

    local text = gunzip(s3_resp.body)
    if not text or text == "" then
        logger.warn("itruyenchu: S3 gunzip failed")
        return nil
    end

    logger.debug("itruyenchu: fetchChapterFromAPI ok, bytes=", #text)
    return text
end

-- Convert plain-text chapter (paragraphs separated by \n\n) to HTML <p> tags.
-- Skips the leading title line if present (starts with "Chương").
local function parseChapterText(text)
    local paragraphs = {}
    for segment in (text .. "\n\n"):gmatch("(.-)\n\n") do
        local trimmed = segment:match("^%s*(.-)%s*$")
        if trimmed ~= "" then
            if not trimmed:match("^Ch\xC6\xB0\xC6\xA1ng%s") then
                table.insert(paragraphs, "<p>" .. trimmed .. "</p>")
            end
        end
    end
    logger.debug("itruyenchu: parseChapterText paragraphs=", #paragraphs)
    return table.concat(paragraphs, "\n")
end

function Adapter:search(keyword, page)
    page = page or 1
    logger.info("itruyenchu: search keyword=", keyword, "page=", page)

    local ok_json, JSON = pcall(require, "json")
    if not ok_json then
        logger.err("itruyenchu: json module not available")
        return {}
    end

    local payload = JSON.encode({
        categories = {},
        minChapter = 0,
        maxChapter = 99999,
        sortBy = "createdAt",
        page = page,
        search = keyword,
    })

    local response, err = Http.post(API_BASE .. "/books/search", payload, {
        ["Content-Type"] = "application/json",
        ["Origin"] = BASE_URL,
        ["Referer"] = BASE_URL .. "/",
    })

    if not response or response.status ~= 200 then
        logger.err("itruyenchu: search API failed", err or (response and response.status))
        return {}
    end

    local ok2, data = pcall(JSON.decode, response.body)
    if not ok2 or not data or not data.data then
        logger.err("itruyenchu: search API parse failed")
        return {}
    end

    local results = {}
    for _, item in ipairs(data.data) do
        if item.slug then
            table.insert(results, {
                id = item.slug,
                title = item.title or item.slug,
                author = item.tacGia or "",
                cover_url = "https://assets.itruyenchu.org/book-cover/" .. item.slug .. "/banner-small.webp",
                url = BASE_URL .. "/truyen/" .. item.slug,
            })
        end
    end

    logger.debug("itruyenchu: search returning", #results, "results")
    return results
end

function Adapter:getNovelInfo(url_or_id)
    local slug = toSlug(url_or_id)
    logger.info("itruyenchu: getNovelInfo slug=", slug)
    local url = BASE_URL .. "/truyen/" .. slug
    local html, err = fetchPage(url)
    if not html then
        logger.warn("itruyenchu: getNovelInfo failed", err)
        return nil
    end

    -- Title: <h1 class="...">title</h1>
    local title = html:match('<h1[^>]*>%s*(.-)%s*</h1>')
    title = title and stripHTML(title) or slug
    logger.info("itruyenchu: getNovelInfo title=", title)

    -- Author: <h2 class="flex items-center gap-1 text-gray-200 ...">
    local author = html:match('<h2 class="flex items%-center gap%-1 text%-gray%-200[^"]*">%s*(.-)%s*</h2>')
    author = author and stripHTML(author) or ""
    logger.info("itruyenchu: getNovelInfo author=", author)

    -- Cover image
    local cover = html:match('src="(https://assets%.itruyenchu%.org/book%-cover/[^"]+banner%-small%.webp)"')
                  or html:match('src="(https://assets%.itruyenchu%.org/book%-cover/[^"]+)"')
    logger.info("itruyenchu: getNovelInfo cover=", cover or "(none)")

    -- Description: paragraphs inside the summary block (div with space-y-2)
    local description = ""
    local desc_block = html:match('class="[^"]*space%-y%-2[^"]*">(.-)</div>')
    if desc_block then
        local paras = {}
        for p in desc_block:gmatch('<p[^>]*>(.-)</p>') do
            local text = stripHTML(p)
            if text ~= "" then table.insert(paras, text) end
        end
        description = table.concat(paras, "\n")
    end
    logger.info("itruyenchu: getNovelInfo description bytes=", #description)

    -- Genres: spans inside the genre badge row (flex flex-wrap my-2)
    local genres = {}
    local genre_block = html:match('class="flex flex%-wrap my%-2[^"]*">(.-)</div>')
    if genre_block then
        for genre_name in genre_block:gmatch('<span[^>]*>%s*(.-)%s*</span>') do
            local g = stripHTML(genre_name)
            if g ~= "" then table.insert(genres, g) end
        end
    end
    logger.info("itruyenchu: getNovelInfo genres=", #genres)

    -- Chapter count: try "N chương" in SSR HTML first, then CDN index
    local chapter_count = 0
    local count_str = html:match('(%d+)%s*ch%C6%B0%C6%A1ng')
                      or html:match('(%d+)%s*chu%CC%9Bo%CC%9Bng')
                      or html:match('(%d+)%s*ch' .. '\xC6\xB0\xC6\xA1' .. 'ng')
    -- simple pattern covers both NFC and literal UTF-8
    count_str = html:match('(%d+)%s*ch\xC6\xB0\xC6\xA1ng')
    if not count_str then
        -- last resort: any digit sequence before the word for chapter
        count_str = html:match('(%d+)%s*ch')
    end
    if count_str then
        chapter_count = tonumber(count_str) or 0
    end
    logger.info("itruyenchu: getNovelInfo chapter_count from HTML=", chapter_count)
    if chapter_count == 0 then
        local index = fetchChapterIndex(slug)
        if index then
            for k in pairs(index) do
                local n = tonumber(k)
                if n and n > chapter_count then chapter_count = n end
            end
            logger.info("itruyenchu: getNovelInfo chapter_count from CDN=", chapter_count)
        end
    end

    local status = "ongoing"
    if html:find("Ho\xC3\xA0n th\xC3\xA0nh", 1, true) then
        status = "completed"
    end
    logger.info("itruyenchu: getNovelInfo status=", status)

    return {
        id = slug,
        title = title,
        author = author,
        description = description,
        cover_url = cover or "",
        status = status,
        genres = genres,
        chapter_count = chapter_count,
        url = url,
    }
end

function Adapter:getChapterList(novel_id)
    local slug = toSlug(novel_id)
    logger.info("itruyenchu: getChapterList slug=", slug)

    -- Try the gzipped chapter index from CDN first (has all titles)
    local chapter_index = fetchChapterIndex(slug)
    if chapter_index then
        -- Index is {"1": {"title": "..."}, "2": {"title": "..."}, ...}
        local total = 0
        for k in pairs(chapter_index) do
            local n = tonumber(k)
            if n and n > total then total = n end
        end
        logger.info("itruyenchu: getChapterList CDN total=", total)

        local chapters = {}
        for i = 1, total do
            local entry = chapter_index[tostring(i)]
            local chapter_title = (entry and entry.title) and ("Chương " .. i .. ": " .. entry.title) or ("Chương " .. i)
            table.insert(chapters, {
                id = BASE_URL .. "/truyen/" .. slug .. "/chuong-" .. i,
                title = chapter_title,
                url = BASE_URL .. "/truyen/" .. slug .. "/chuong-" .. i,
                index = i,
            })
        end
        logger.info("itruyenchu: getChapterList returning", #chapters, "chapters (CDN)")
        return chapters
    end

    -- Fallback: scrape novel detail page for chapter count
    logger.info("itruyenchu: getChapterList CDN failed, falling back to scrape")
    local url = BASE_URL .. "/truyen/" .. slug
    local html, err = fetchPage(url)
    if not html then
        logger.warn("itruyenchu: getChapterList fallback failed", err)
        return {}
    end

    local count_str = html:match('(%d+)%s*ch\xC6\xB0\xC6\xA1ng')
    local total = tonumber(count_str) or 0
    logger.info("itruyenchu: getChapterList fallback total=", total)
    if total == 0 then return {} end

    local chapters = {}
    for i = 1, total do
        table.insert(chapters, {
            id = BASE_URL .. "/truyen/" .. slug .. "/chuong-" .. i,
            title = "Chương " .. i,
            url = BASE_URL .. "/truyen/" .. slug .. "/chuong-" .. i,
            index = i,
        })
    end
    logger.info("itruyenchu: getChapterList returning", #chapters, "chapters (fallback)")
    return chapters
end

function Adapter:getChapterContent(chapter_id)
    local url
    if chapter_id:match("^https?://") then
        url = chapter_id
    elseif chapter_id:match("^/") then
        url = BASE_URL .. chapter_id
    else
        logger.err("itruyenchu: invalid chapter_id", chapter_id)
        return nil
    end
    logger.debug("itruyenchu: getChapterContent url=", url)

    -- Extract slug and chapter number for the content API
    local novel_slug, chapter_num_str = url:match("/truyen/([^/]+)/chuong%-(%d+)")
    local chapter_num = tonumber(chapter_num_str)

    -- Try the content API first (requires JWT login)
    local token = AuthManager.getSessionToken(Adapter.id)
    if token and novel_slug and chapter_num then
        logger.debug("itruyenchu: trying content API for", novel_slug, chapter_num)
        local plain_text = fetchChapterFromAPI(novel_slug, chapter_num, token)
        if plain_text then
            local content_html = parseChapterText(plain_text)
            local next_chapter_id, prev_chapter_id
            if chapter_num > 1 then
                prev_chapter_id = BASE_URL .. "/truyen/" .. novel_slug .. "/chuong-" .. (chapter_num - 1)
            end
            next_chapter_id = BASE_URL .. "/truyen/" .. novel_slug .. "/chuong-" .. (chapter_num + 1)

            local html_for_title = fetchPage(url)
            local chapter_title = url
            if html_for_title then
                local page_title = html_for_title:match("<title>(.-)</title>") or ""
                chapter_title = page_title:match(" %- (Ch\xC6\xB0\xC6\xA1ng%s*%d+[^|]*)|")
                             or page_title:match("(Ch\xC6\xB0\xC6\xA1ng%s*%d+[^|]*)")
                             or page_title
                chapter_title = chapter_title:match("^%s*(.-)%s*$")
            end
            logger.debug("itruyenchu: content API path succeeded")
            return {
                title = chapter_title,
                content_html = content_html,
                next_chapter_id = next_chapter_id,
                prev_chapter_id = prev_chapter_id,
            }
        end
        logger.debug("itruyenchu: content API failed, falling back to HTML scraping")
    end

    local html, err = fetchPage(url)
    if not html then
        logger.error("itruyenchu: getChapterContent failed", err)
        return nil
    end

    -- Title from <title>: "Novel - Chương N: Title | itruyenchu"
    local page_title = html:match("<title>(.-)</title>") or ""
    local chapter_title = page_title:match(" %- (Ch\xC6\xB0\xC6\xA1ng%s*%d+[^|]*)|")
                          or page_title:match("(Ch\xC6\xB0\xC6\xA1ng%s*%d+[^|]*)")
                          or page_title
    chapter_title = chapter_title:match("^%s*(.-)%s*$")
    logger.debug("itruyenchu: getChapterContent title=", chapter_title)

    -- Content paragraphs from <div class="content mx-auto">
    -- Each paragraph: <p data-line="N" class="...">text</p>
    -- First paragraph (data-line="0") is the chapter title line, skip it
    local paragraphs = {}

    local content_block = html:match('<div class="content mx%-auto">(.-)</div>%s*</div>%s*</main>')
    if not content_block then
        content_block = html:match('<div class="content mx%-auto">(.-)</div>')
    end
    logger.debug("itruyenchu: getChapterContent content_block found=", content_block ~= nil)

    if content_block then
        for data_line, p_content in content_block:gmatch('<p[^>]*data%-line="(%d+)"[^>]*>(.-)</p>') do
            if tonumber(data_line) > 0 then  -- skip line 0 (chapter title heading)
                local text = stripHTML(p_content)
                if text ~= "" then
                    table.insert(paragraphs, "<p>" .. text .. "</p>")
                end
            end
        end
    end

    -- Fallback: all data-line paragraphs from full HTML (skip line 0)
    if #paragraphs == 0 then
        logger.info("itruyenchu: getChapterContent content_block empty, trying full HTML fallback")
        for data_line, p_content in html:gmatch('<p[^>]*data%-line="(%d+)"[^>]*>(.-)</p>') do
            if tonumber(data_line) > 0 then
                local text = stripHTML(p_content)
                if text ~= "" then
                    table.insert(paragraphs, "<p>" .. text .. "</p>")
                end
            end
        end
    end

    logger.debug("itruyenchu: getChapterContent paragraphs=", #paragraphs)

    local content_html = table.concat(paragraphs, "\n")

    -- Prev/next via sequential chapter numbering
    local next_chapter_id, prev_chapter_id

    if novel_slug and chapter_num then
        if chapter_num > 1 then
            prev_chapter_id = BASE_URL .. "/truyen/" .. novel_slug .. "/chuong-" .. (chapter_num - 1)
        end
        next_chapter_id = BASE_URL .. "/truyen/" .. novel_slug .. "/chuong-" .. (chapter_num + 1)
    end

    return {
        title = chapter_title,
        content_html = content_html,
        next_chapter_id = next_chapter_id,
        prev_chapter_id = prev_chapter_id,
    }
end

return Adapter
