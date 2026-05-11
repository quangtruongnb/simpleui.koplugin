-- webnovel/lib/librarymanager.lua — SimpleUI WebNovel module
local Storage = require("webnovel/lib/storage")
local logger = require("logger")

local LibraryManager = {
    library = nil,
}

function LibraryManager.getLibraryPath()
    return Storage.getDataDir() .. "/library.json"
end

function LibraryManager.load()
    local library = Storage.readJSON(LibraryManager.getLibraryPath())
    if not library then
        library = {}
        Storage.writeJSON(LibraryManager.getLibraryPath(), library)
    end
    LibraryManager.library = library
    return library
end

function LibraryManager.save()
    if LibraryManager.library then
        Storage.writeJSON(LibraryManager.getLibraryPath(), LibraryManager.library)
    end
end

function LibraryManager.getNovelKey(adapter_id, novel_id)
    return adapter_id .. "_" .. novel_id
end

function LibraryManager.getNovelDir(adapter_id, novel_id)
    return Storage.getNovelsDir() .. "/" .. LibraryManager.getNovelKey(adapter_id, novel_id)
end

function LibraryManager.findNovel(adapter_id, novel_id)
    local library = LibraryManager.library or LibraryManager.load()
    for _, novel in ipairs(library) do
        if novel.adapter_id == adapter_id and novel.novel_id == novel_id then
            return novel
        end
    end
    return nil
end

function LibraryManager.addNovel(novel_info)
    local library = LibraryManager.library or LibraryManager.load()

    local existing = LibraryManager.findNovel(novel_info.adapter_id, novel_info.novel_id)
    if existing then
        return existing
    end

    local now = os.date("!%Y-%m-%dT%H:%M:%SZ")
    local novel = {
        novel_id = novel_info.novel_id,
        adapter_id = novel_info.adapter_id,
        title = novel_info.title,
        author = novel_info.author,
        cover_path = novel_info.cover_path,
        last_read_chapter = nil,
        downloaded_chapters = {},
        total_chapters = novel_info.total_chapters or 0,
        status = "plan_to_read",
        added_at = now,
        updated_at = now,
    }

    table.insert(library, novel)
    LibraryManager.library = library
    LibraryManager.save()

    local novel_dir = LibraryManager.getNovelDir(novel_info.adapter_id, novel_info.novel_id)
    Storage.ensureDir(novel_dir)
    Storage.ensureDir(novel_dir .. "/chapters")

    return novel
end

function LibraryManager.updateNovel(adapter_id, novel_id, updates)
    local library = LibraryManager.library or LibraryManager.load()

    for i, novel in ipairs(library) do
        if novel.adapter_id == adapter_id and novel.novel_id == novel_id then
            for k, v in pairs(updates) do
                novel[k] = v
            end
            novel.updated_at = os.date("!%Y-%m-%dT%H:%M:%SZ")
            LibraryManager.library = library
            LibraryManager.save()
            return novel
        end
    end

    return nil
end

function LibraryManager.removeNovel(adapter_id, novel_id)
    local library = LibraryManager.library or LibraryManager.load()

    for i, novel in ipairs(library) do
        if novel.adapter_id == adapter_id and novel.novel_id == novel_id then
            table.remove(library, i)
            LibraryManager.library = library
            LibraryManager.save()

            -- Clean up stored files: novel directory and cover image
            local novel_dir = LibraryManager.getNovelDir(adapter_id, novel_id)
            Storage.removeDir(novel_dir)
            local cover_path = Storage.getCoverPath(adapter_id, novel_id)
            Storage.deleteFile(cover_path)

            return true
        end
    end

    return false
end

function LibraryManager.getAllNovels()
    return LibraryManager.library or LibraryManager.load()
end

function LibraryManager.getNovelsByStatus(status)
    local library = LibraryManager.library or LibraryManager.load()
    local filtered = {}
    for _, novel in ipairs(library) do
        if novel.status == status then
            table.insert(filtered, novel)
        end
    end
    return filtered
end

function LibraryManager.setNovelStatus(adapter_id, novel_id, status)
    return LibraryManager.updateNovel(adapter_id, novel_id, {status = status})
end

function LibraryManager.markChapterDownloaded(adapter_id, novel_id, chapter_id)
    local novel = LibraryManager.findNovel(adapter_id, novel_id)
    if not novel then
        return false
    end

    for _, ch in ipairs(novel.downloaded_chapters) do
        if ch == chapter_id then
            return true
        end
    end

    table.insert(novel.downloaded_chapters, chapter_id)
    LibraryManager.save()
    return true
end

function LibraryManager.setLastReadChapter(adapter_id, novel_id, chapter_id)
    return LibraryManager.updateNovel(adapter_id, novel_id, {
        last_read_chapter = chapter_id,
        status = "reading",
    })
end

function LibraryManager.getNovelMetadata(adapter_id, novel_id)
    local novel_dir = LibraryManager.getNovelDir(adapter_id, novel_id)
    return Storage.readJSON(novel_dir .. "/metadata.json")
end

function LibraryManager.saveNovelMetadata(adapter_id, novel_id, metadata)
    local novel_dir = LibraryManager.getNovelDir(adapter_id, novel_id)
    Storage.ensureDir(novel_dir)
    return Storage.writeJSON(novel_dir .. "/metadata.json", metadata)
end

function LibraryManager.getEpubPath(adapter_id, novel_id)
    local novel_dir = LibraryManager.getNovelDir(adapter_id, novel_id)
    return novel_dir .. "/novel.epub"
end

function LibraryManager.getChapterPath(adapter_id, novel_id, chapter_id)
    local novel_dir = LibraryManager.getNovelDir(adapter_id, novel_id)
    -- Strip URL scheme/host so a chapter_id like https://host/truyen/slug/chuong-48
    -- becomes a safe relative filename like truyen_slug_chuong-48
    local safe_id = chapter_id:gsub("^https?://[^/]+/", ""):gsub("/", "_")
    return novel_dir .. "/chapters/" .. safe_id .. ".html"
end

return LibraryManager
