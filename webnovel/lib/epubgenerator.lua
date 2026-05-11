-- webnovel/lib/epubgenerator.lua — SimpleUI WebNovel module
local Storage = require("webnovel/lib/storage")
local ContentCleaner = require("webnovel/lib/contentcleaner")
local LibraryManager = require("webnovel/lib/librarymanager")
local Archiver = require("ffi/archiver")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")

local EpubGenerator = {}

local MIMETYPE = "application/epub+zip"

local CONTAINER_XML = [[<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>]]

local STYLE_CSS = [[
body {
  font-family: serif;
  line-height: 1.5;
  margin: 5%;
  text-align: justify;
}
h1 {
  text-align: center;
  margin-bottom: 1em;
}
p {
  text-indent: 1.5em;
  margin: 0.5em 0;
}
]]

function EpubGenerator.generateUUID()
    local random = math.random
    local template = "xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx"
    return string.gsub(template, "[xy]", function(c)
        local v = (c == "x") and random(0, 0xf) or random(8, 0xb)
        return string.format("%x", v)
    end)
end

function EpubGenerator.escapeXml(str)
    if not str then return "" end
    str = str:gsub("&", "&amp;")
    str = str:gsub("<", "&lt;")
    str = str:gsub(">", "&gt;")
    str = str:gsub('"', "&quot;")
    str = str:gsub("'", "&apos;")
    return str
end

--- Detect the cover image media-type from a file path.
-- Returns (media_type, epub_filename) or nil if no supported format.
local function detectCoverFormat(cover_path)
    local ext = cover_path:lower():match("%.(%w+)$")
    local map = {
        jpg  = { mime = "image/jpeg",    filename = "cover.jpg"  },
        jpeg = { mime = "image/jpeg",    filename = "cover.jpg"  },
        png  = { mime = "image/png",     filename = "cover.png"  },
        webp = { mime = "image/webp",    filename = "cover.webp" },
        gif  = { mime = "image/gif",     filename = "cover.gif"  },
    }
    local info = ext and map[ext]
    if info then
        return info.mime, info.filename
    end
    -- Default to JPEG when extension is unknown
    return "image/jpeg", "cover.jpg"
end

function EpubGenerator.generateCoverXhtml(cover_filename)
    return [[<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.1//EN" "http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd">
<html xmlns="http://www.w3.org/1999/xhtml">
<head>
  <title>Cover</title>
  <style type="text/css">
    body { margin: 0; padding: 0; text-align: center; }
    img  { max-width: 100%; max-height: 100%; }
  </style>
</head>
<body>
  <div>
    <img src="images/]] .. cover_filename .. [[" alt="Cover"/>
  </div>
</body>
</html>]]
end

function EpubGenerator.generateContentOpf(metadata, chapters, cover_info)
    local uuid = EpubGenerator.generateUUID()
    local manifest_items = {}
    local spine_items = {}

    -- Cover image + cover page entries
    if cover_info then
        table.insert(manifest_items, string.format(
            '    <item id="cover-image" href="images/%s" media-type="%s" properties="cover-image"/>',
            cover_info.filename, cover_info.mime
        ))
        table.insert(manifest_items,
            '    <item id="cover" href="cover.xhtml" media-type="application/xhtml+xml"/>'
        )
        table.insert(spine_items, '    <itemref idref="cover"/>')
    end

    for i, chapter in ipairs(chapters) do
        local id = "chapter" .. string.format("%03d", i)
        table.insert(manifest_items, string.format(
            '    <item id="%s" href="chapters/%s.xhtml" media-type="application/xhtml+xml"/>',
            id, chapter.id
        ))
        table.insert(spine_items, string.format('    <itemref idref="%s"/>', id))
    end

    local cover_meta = ""
    if cover_info then
        cover_meta = '\n    <meta name="cover" content="cover-image"/>'
    end

    return [[<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="BookId">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="BookId">urn:uuid:]] .. uuid .. [[</dc:identifier>
    <dc:title>]] .. EpubGenerator.escapeXml(metadata.title) .. [[</dc:title>
    <dc:creator>]] .. EpubGenerator.escapeXml(metadata.author) .. [[</dc:creator>
    <dc:language>]] .. (metadata.language or "en") .. [[</dc:language>
    <meta property="dcterms:modified">]] .. os.date("!%Y-%m-%dT%H:%M:%SZ") .. [[</meta>]] .. cover_meta .. [[

  </metadata>
  <manifest>
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
    <item id="style" href="style.css" media-type="text/css"/>
]] .. table.concat(manifest_items, "\n") .. [[

  </manifest>
  <spine toc="ncx">
]] .. table.concat(spine_items, "\n") .. [[

  </spine>
</package>]]
end

function EpubGenerator.generateTocNcx(metadata, chapters)
    local nav_points = {}

    for i, chapter in ipairs(chapters) do
        table.insert(nav_points, string.format([[
    <navPoint id="navpoint%d" playOrder="%d">
      <navLabel><text>%s</text></navLabel>
      <content src="chapters/%s.xhtml"/>
    </navPoint>]], i, i, EpubGenerator.escapeXml(chapter.title), chapter.id))
    end

    return [[<?xml version="1.0" encoding="UTF-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
  <head>
    <meta name="dtb:uid" content="urn:uuid:]] .. EpubGenerator.generateUUID() .. [["/>
    <meta name="dtb:depth" content="1"/>
    <meta name="dtb:totalPageCount" content="0"/>
    <meta name="dtb:maxPageNumber" content="0"/>
  </head>
  <docTitle><text>]] .. EpubGenerator.escapeXml(metadata.title) .. [[</text></docTitle>
  <navMap>
]] .. table.concat(nav_points, "\n") .. [[

  </navMap>
</ncx>]]
end

function EpubGenerator.generateChapterXhtml(chapter_id, title, content)
    return [[<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.1//EN" "http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd">
<html xmlns="http://www.w3.org/1999/xhtml">
<head>
  <title>]] .. EpubGenerator.escapeXml(title) .. [[</title>
  <link rel="stylesheet" type="text/css" href="../style.css"/>
</head>
<body>
  <h1>]] .. EpubGenerator.escapeXml(title) .. [[</h1>
  ]] .. ContentCleaner.normalizeParagraphs(content) .. [[

</body>
</html>]]
end

function EpubGenerator.generate(adapter_id, novel_id)
    local novel = LibraryManager.findNovel(adapter_id, novel_id)
    if not novel then
        return nil, "Novel not found in library"
    end

    local metadata = LibraryManager.getNovelMetadata(adapter_id, novel_id)
    if not metadata then
        return nil, "Novel metadata not found"
    end

    local novel_dir = LibraryManager.getNovelDir(adapter_id, novel_id)
    local epub_path = novel_dir .. "/novel.epub"

    -- Detect cover image on disk; download from metadata.cover_url if missing
    local cover_info = nil
    local cover_path = novel.cover_path or Storage.getCoverPath(adapter_id, novel_id)
    if not cover_path or lfs.attributes(cover_path, "mode") ~= "file" then
        -- Try downloading cover from the URL stored in metadata
        if metadata.cover_url and metadata.cover_url ~= "" then
            cover_path = Storage.getCoverPath(adapter_id, novel_id)
            Storage.ensureDir(cover_path:match("(.+)/[^/]+$"))
            local Http = require("webnovel/lib/http")
            local ok, err = Http.downloadFile(metadata.cover_url, cover_path)
            if not ok then
                logger.warn("EpubGenerator: cover download failed:", tostring(err))
                cover_path = nil
            else
                logger.info("EpubGenerator: cover downloaded from", metadata.cover_url)
            end
        else
            cover_path = nil
        end
    end
    if cover_path and lfs.attributes(cover_path, "mode") == "file" then
        local mime, filename = detectCoverFormat(cover_path)
        local cover_data = Storage.readFile(cover_path)
        if cover_data and #cover_data > 0 then
            cover_info = {
                path = cover_path,
                mime = mime,
                filename = filename,
                data = cover_data,
            }
            logger.info("EpubGenerator: cover found", cover_path, mime)
        end
    end

    local chapters = {}
    for _, ch in ipairs(metadata.chapters or {}) do
        if ch.downloaded then
            local chapter_path = LibraryManager.getChapterPath(adapter_id, novel_id, ch.id)
            local content = Storage.readFile(chapter_path)
            if content then
                local safe_id = ch.id:gsub("^https?://[^/]+/", ""):gsub("/", "_")
                table.insert(chapters, {
                    id = safe_id,
                    title = ch.title,
                    content = content,
                    index = ch.index,
                    order = #chapters + 1,
                })
            end
        end
    end

    if #chapters == 0 then
        return nil, "No downloaded chapters found"
    end

    table.sort(chapters, function(a, b)
        local ai = tonumber(a.index)
        local bi = tonumber(b.index)
        if ai and bi and ai ~= bi then
            return ai < bi
        end
        return a.order < b.order
    end)

    local writer = Archiver.Writer:new()
    if not writer:open(epub_path, "epub") then
        return nil, "Failed to open EPUB writer: " .. (writer.err or "unknown error")
    end

    -- mimetype must be first and uncompressed (EPUB spec)
    writer:setZipCompression("store")
    writer:addFileFromMemory("mimetype", MIMETYPE)

    writer:setZipCompression("deflate")
    writer:addFileFromMemory("META-INF/container.xml", CONTAINER_XML)
    writer:addFileFromMemory("OEBPS/style.css", STYLE_CSS)

    -- Add cover image and cover page
    if cover_info then
        writer:setZipCompression("store")  -- images don't compress well
        writer:addFileFromMemory("OEBPS/images/" .. cover_info.filename, cover_info.data)
        writer:setZipCompression("deflate")
        writer:addFileFromMemory("OEBPS/cover.xhtml", EpubGenerator.generateCoverXhtml(cover_info.filename))
    end

    for _, chapter in ipairs(chapters) do
        local xhtml = EpubGenerator.generateChapterXhtml(chapter.id, chapter.title, chapter.content)
        writer:addFileFromMemory("OEBPS/chapters/" .. chapter.id .. ".xhtml", xhtml)
    end

    writer:addFileFromMemory("OEBPS/content.opf", EpubGenerator.generateContentOpf(metadata, chapters, cover_info))
    writer:addFileFromMemory("OEBPS/toc.ncx", EpubGenerator.generateTocNcx(metadata, chapters))

    writer:close()
    if writer.err then
        return nil, "Failed to write EPUB: " .. writer.err
    end

    return epub_path, nil
end

return EpubGenerator
