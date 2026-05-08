-- webnovel/lib/contentcleaner.lua — SimpleUI WebNovel module
-- HTML sanitization and normalization for chapter content.
local ContentCleaner = {}

local REMOVE_TAGS = {
    "script",
    "style",
    "iframe",
    "noscript",
    "object",
    "embed",
    "applet",
    "form",
    "input",
    "button",
    "select",
    "textarea",
}

local REMOVE_PATTERNS = {
    "<!%-%-.-%-%->" ,
    "<meta[^>]*>",
    "<link[^>]*>",
}

local AD_CLASS_PATTERNS = {
    "ads?[_%-]?",
    "banner",
    "sponsor",
    "promo",
    "advert",
    "social",
    "share",
    "comment",
    "related",
    "recommend",
}

function ContentCleaner.removeTag(html, tag)
    local pattern = "<" .. tag .. "[^>]*>.-</" .. tag .. ">"
    html = html:gsub(pattern, "")
    local self_closing = "<" .. tag .. "[^>]*/>"
    html = html:gsub(self_closing, "")
    local unclosed = "<" .. tag .. "[^>]*>"
    html = html:gsub(unclosed, "")
    return html
end

function ContentCleaner.removeAdElements(html)
    for _, pattern in ipairs(AD_CLASS_PATTERNS) do
        html = html:gsub('<div[^>]*class="[^"]*' .. pattern .. '[^"]*"[^>]*>.-</div>', "")
        html = html:gsub("<div[^>]*class='[^']*" .. pattern .. "[^']*'[^>]*>.-</div>", "")
    end
    return html
end

function ContentCleaner.normalizeWhitespace(html)
    html = html:gsub("\r\n", "\n")
    html = html:gsub("\r", "\n")
    html = html:gsub("[\t ]+", " ")
    html = html:gsub("\n[ \t]+", "\n")
    html = html:gsub("[ \t]+\n", "\n")
    html = html:gsub("\n\n\n+", "\n\n")
    return html
end

function ContentCleaner.normalizeParagraphs(html)
    html = html:gsub("<br%s*/?>%s*<br%s*/?>", "</p><p>")
    html = html:gsub("\n\n+", "</p><p>")
    if not html:match("^%s*<p") then
        html = "<p>" .. html
    end
    if not html:match("</p>%s*$") then
        html = html .. "</p>"
    end
    return html
end

function ContentCleaner.fixEncoding(html)
    html = html:gsub("\239\187\191", "")
    html = html:gsub("&nbsp;", " ")
    html = html:gsub("&amp;", "&")
    html = html:gsub("&lt;", "<")
    html = html:gsub("&gt;", ">")
    html = html:gsub("&quot;", '"')
    html = html:gsub("&#(%d+);", function(n)
        local num = tonumber(n)
        if num and num < 256 then
            return string.char(num)
        end
        return "&#" .. n .. ";"
    end)
    return html
end

function ContentCleaner.extractText(html)
    local text = html:gsub("<[^>]+>", " ")
    text = ContentCleaner.fixEncoding(text)
    text = ContentCleaner.normalizeWhitespace(text)
    return text:match("^%s*(.-)%s*$")
end

function ContentCleaner.clean(html)
    if not html or html == "" then
        return ""
    end

    for _, tag in ipairs(REMOVE_TAGS) do
        html = ContentCleaner.removeTag(html, tag)
    end

    for _, pattern in ipairs(REMOVE_PATTERNS) do
        html = html:gsub(pattern, "")
    end

    html = ContentCleaner.removeAdElements(html)
    html = ContentCleaner.fixEncoding(html)
    html = ContentCleaner.normalizeWhitespace(html)

    return html
end

function ContentCleaner.cleanForEpub(html, title)
    html = ContentCleaner.clean(html)
    html = ContentCleaner.normalizeParagraphs(html)

    local xhtml = [[<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.1//EN" "http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd">
<html xmlns="http://www.w3.org/1999/xhtml">
<head>
<title>]] .. (title or "Chapter") .. [[</title>
<link rel="stylesheet" type="text/css" href="../style.css"/>
</head>
<body>
<h1>]] .. (title or "Chapter") .. [[</h1>
]] .. html .. [[
</body>
</html>]]

    return xhtml
end

return ContentCleaner
