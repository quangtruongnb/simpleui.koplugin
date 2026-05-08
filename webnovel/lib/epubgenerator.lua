-- webnovel/lib/epubgenerator.lua — SimpleUI WebNovel module
local Storage = require("webnovel/lib/storage")
local ContentCleaner = require("webnovel/lib/contentcleaner")
local LibraryManager = require("webnovel/lib/librarymanager")
local Archiver = require("ffi/archiver")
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

function EpubGenerator.generateContentOpf(metadata, chapters)
    local uuid = EpubGenerator.generateUUID()
    local manifest_items = {}
    local spine_items = {}

    for i, chapter in ipairs(chapters) do
        local id = "chapter" .. string.format("%03d", i)
        table.insert(manifest_items, string.format(
            '    <item id="%s" href="chapters/%s.xhtml" media-type="application/xhtml+xml"/>',
            id, chapter.id
        ))
        table.insert(spine_items, string.format('    <itemref idref="%s"/>', id))
    end

    return [[<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="BookId">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="BookId">urn:uuid:]] .. uuid .. [[</dc:identifier>
    <dc:title>]] .. EpubGenerator.escapeXml(metadata.title) .. [[</dc:title>
    <dc:creator>]] .. EpubGenerator.escapeXml(metadata.author) .. [[</dc:creator>
    <dc:language>]] .. (metadata.language or "en") .. [[</dc:language>
    <meta property="dcterms:modified">]] .. os.date("!%Y-%m-%dT%H:%M:%SZ") .. [[</meta>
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

    for _, chapter in ipairs(chapters) do
        local xhtml = EpubGenerator.generateChapterXhtml(chapter.id, chapter.title, chapter.content)
        writer:addFileFromMemory("OEBPS/chapters/" .. chapter.id .. ".xhtml", xhtml)
    end

    writer:addFileFromMemory("OEBPS/content.opf", EpubGenerator.generateContentOpf(metadata, chapters))
    writer:addFileFromMemory("OEBPS/toc.ncx", EpubGenerator.generateTocNcx(metadata, chapters))

    writer:close()
    if writer.err then
        return nil, "Failed to write EPUB: " .. writer.err
    end

    return epub_path, nil
end

return EpubGenerator
