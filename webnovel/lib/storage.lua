-- webnovel/lib/storage.lua — SimpleUI WebNovel module
-- File I/O + data directory management for webnovel data.
local lfs = require("libs/libkoreader-lfs")
local DataStorage = require("datastorage")
local JSON = require("json")
local logger = require("logger")

local Storage = {}

function Storage.getDataDir()
    return DataStorage:getDataDir() .. "/webnovel"
end

function Storage.getAdaptersDir()
    return Storage.getDataDir() .. "/adapters"
end

function Storage.getNovelsDir()
    return Storage.getDataDir() .. "/novels"
end

function Storage.getAuthDir()
    return Storage.getDataDir() .. "/auth"
end

function Storage.getCoversDir()
    return Storage.getDataDir() .. "/covers"
end

function Storage.getCoverPath(adapter_id, novel_id)
    return Storage.getCoversDir() .. "/" .. adapter_id .. "_" .. novel_id .. ".jpg"
end

function Storage.saveCover(adapter_id, novel_id, image_data)
    local cover_path = Storage.getCoverPath(adapter_id, novel_id)
    return Storage.writeFile(cover_path, image_data, true)
end

function Storage.ensureDir(path)
    if lfs.attributes(path, "mode") ~= "directory" then
        local parent = path:match("(.+)/[^/]+$")
        if parent then
            Storage.ensureDir(parent)
        end
        lfs.mkdir(path)
    end
end

function Storage.ensureDataDirs()
    Storage.ensureDir(Storage.getDataDir())
    Storage.ensureDir(Storage.getAdaptersDir())
    Storage.ensureDir(Storage.getNovelsDir())
    Storage.ensureDir(Storage.getAuthDir())
    Storage.ensureDir(Storage.getCoversDir())
end

function Storage.readJSON(filepath)
    local file = io.open(filepath, "r")
    if not file then
        return nil
    end
    local content = file:read("*all")
    file:close()
    local ok, data = pcall(JSON.decode, content)
    if not ok then
        logger.warn("Storage: Failed to parse JSON from", filepath)
        return nil
    end
    return data
end

function Storage.writeJSON(filepath, data)
    local ok, content = pcall(JSON.encode, data)
    if not ok then
        logger.warn("Storage: Failed to encode JSON for", filepath)
        return false
    end
    local file = io.open(filepath, "w")
    if not file then
        logger.warn("Storage: Failed to open file for writing", filepath)
        return false
    end
    file:write(content)
    file:close()
    return true
end

function Storage.readFile(filepath)
    local file = io.open(filepath, "r")
    if not file then
        return nil
    end
    local content = file:read("*all")
    file:close()
    return content
end

function Storage.writeFile(filepath, content, binary)
    local file = io.open(filepath, binary and "wb" or "w")
    if not file then
        return false
    end
    file:write(content)
    file:close()
    return true
end

function Storage.fileExists(filepath)
    return lfs.attributes(filepath, "mode") == "file"
end

function Storage.dirExists(path)
    return lfs.attributes(path, "mode") == "directory"
end

function Storage.listFiles(dir, pattern)
    local files = {}
    if not Storage.dirExists(dir) then
        return files
    end
    for entry in lfs.dir(dir) do
        if entry ~= "." and entry ~= ".." then
            if not pattern or entry:match(pattern) then
                table.insert(files, entry)
            end
        end
    end
    return files
end

function Storage.deleteFile(filepath)
    return os.remove(filepath)
end

function Storage.removeDir(path)
    if not Storage.dirExists(path) then return end
    for entry in lfs.dir(path) do
        if entry ~= "." and entry ~= ".." then
            local full = path .. "/" .. entry
            if lfs.attributes(full, "mode") == "directory" then
                Storage.removeDir(full)
            else
                os.remove(full)
            end
        end
    end
    os.remove(path)
end

function Storage.sanitizeFilename(name)
    return name:gsub("[^%w%s%-_]", ""):gsub("%s+", "_"):sub(1, 100)
end

function Storage.getDownloadQueuePath()
    return Storage.getDataDir() .. "/download_queue.json"
end

function Storage.loadDownloadQueue()
    return Storage.readJSON(Storage.getDownloadQueuePath()) or {}
end

function Storage.saveDownloadQueue(queue)
    return Storage.writeJSON(Storage.getDownloadQueuePath(), queue)
end

return Storage
