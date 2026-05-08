-- webnovel/lib/adapterloader.lua — SimpleUI WebNovel module
local Storage = require("webnovel/lib/storage")
local Http = require("webnovel/lib/http")
local logger = require("logger")

local AdapterLoader = {
    adapters = {},
    registry = nil,
}

local REQUIRED_FIELDS = {"id", "name", "url", "language"}
local REQUIRED_METHODS = {"search", "getNovelInfo", "getChapterList", "getChapterContent"}

function AdapterLoader.getRegistryPath()
    return Storage.getAdaptersDir() .. "/adapters.json"
end

function AdapterLoader.loadRegistry()
    local registry = Storage.readJSON(AdapterLoader.getRegistryPath())
    if not registry then
        registry = {
            version = "1.0.0",
            repo_urls = {},
            adapters = {},
        }
        Storage.writeJSON(AdapterLoader.getRegistryPath(), registry)
    end
    AdapterLoader.registry = registry
    return registry
end

function AdapterLoader.saveRegistry()
    if AdapterLoader.registry then
        Storage.writeJSON(AdapterLoader.getRegistryPath(), AdapterLoader.registry)
    end
end

function AdapterLoader.validateAdapter(adapter)
    if type(adapter) ~= "table" then
        return false, "Adapter is not a table"
    end

    for _, field in ipairs(REQUIRED_FIELDS) do
        if not adapter[field] then
            return false, "Missing required field: " .. field
        end
    end

    for _, method in ipairs(REQUIRED_METHODS) do
        if type(adapter[method]) ~= "function" then
            return false, "Missing required method: " .. method
        end
    end

    return true, nil
end

function AdapterLoader.loadAdapterFromFile(filepath)
    local chunk, err = loadfile(filepath)
    if not chunk then
        logger.warn("AdapterLoader: Failed to load", filepath, err)
        return nil, err
    end

    local ok, adapter = pcall(chunk)
    if not ok then
        logger.warn("AdapterLoader: Failed to execute", filepath, adapter)
        return nil, adapter
    end

    local valid, validation_err = AdapterLoader.validateAdapter(adapter)
    if not valid then
        logger.warn("AdapterLoader: Invalid adapter", filepath, validation_err)
        return nil, validation_err
    end

    adapter._filepath = filepath
    return adapter, nil
end

function AdapterLoader.loadBuiltinAdapters()
    -- Resolve the plugin root directory using multiple strategies, since
    -- KOReader's plugin loader may set the Lua chunk source to a bare name
    -- (no "@" prefix / no real path), which breaks the debug.getinfo approach.
    local plugin_dir = nil

    -- Strategy 1: debug.getinfo with real path (standard case)
    local src = debug.getinfo(1, 'S').source
    if src:sub(1, 1) == "@" then
        src = src:sub(2)
        -- src = ".../simpleui.koplugin/webnovel/lib/adapterloader.lua"
        local lib_dir = src:match("(.*/)") or ""
        plugin_dir = lib_dir:match("(.+/)[^/]+/[^/]+/$") or ""
        if plugin_dir == "" then plugin_dir = nil end
    end

    -- Strategy 2: look up our own module in package.loaded
    if not plugin_dir then
        for mod_name, mod_val in pairs(package.loaded) do
            if mod_val == AdapterLoader then
                -- mod_name is something like "webnovel/lib/adapterloader"
                -- find the file via package.path
                local rel = mod_name:gsub("%.", "/") .. ".lua"
                for path_entry in package.path:gmatch("[^;]+") do
                    local candidate = path_entry:gsub("%?", rel)
                    local f = io.open(candidate, "r")
                    if f then
                        f:close()
                        local lib_dir = candidate:match("(.*/)") or ""
                        local pd = lib_dir:match("(.+/)[^/]+/[^/]+/$") or ""
                        if pd ~= "" and Storage.dirExists(pd) then
                            plugin_dir = pd
                            break
                        end
                    end
                end
                break
            end
        end
    end

    if not plugin_dir then
        logger.warn("AdapterLoader: could not resolve plugin directory for builtin adapters")
        return
    end

    local adapters_dir = plugin_dir .. "webnovel/adapters"

    if not Storage.dirExists(adapters_dir) then
        logger.warn("AdapterLoader: builtin adapters dir not found:", adapters_dir)
        return
    end

    local files = Storage.listFiles(adapters_dir, "%.lua$")
    for _, file in ipairs(files) do
        local filepath = adapters_dir .. "/" .. file
        local adapter, err = AdapterLoader.loadAdapterFromFile(filepath)
        if adapter then
            AdapterLoader.adapters[adapter.id] = adapter
            logger.info("AdapterLoader: Loaded builtin adapter", adapter.id)
        end
    end
end

function AdapterLoader.loadUserAdapters()
    local adapters_dir = Storage.getAdaptersDir()

    if not Storage.dirExists(adapters_dir) then
        return
    end

    local files = Storage.listFiles(adapters_dir, "%.lua$")
    for _, file in ipairs(files) do
        local filepath = adapters_dir .. "/" .. file
        local adapter, err = AdapterLoader.loadAdapterFromFile(filepath)
        if adapter then
            AdapterLoader.adapters[adapter.id] = adapter
            logger.info("AdapterLoader: Loaded user adapter", adapter.id)
        end
    end
end

function AdapterLoader.loadAll()
    AdapterLoader.adapters = {}
    AdapterLoader.loadRegistry()
    AdapterLoader.loadBuiltinAdapters()
    AdapterLoader.loadUserAdapters()
    return AdapterLoader.adapters
end

function AdapterLoader.getAdapter(id)
    return AdapterLoader.adapters[id]
end

function AdapterLoader.getAllAdapters()
    return AdapterLoader.adapters
end

function AdapterLoader.getEnabledAdapters()
    local enabled = {}
    local registry = AdapterLoader.registry or AdapterLoader.loadRegistry()
    local enabled_list = registry.enabled_adapters or {"*"}

    for id, adapter in pairs(AdapterLoader.adapters) do
        local is_enabled = false
        for _, pattern in ipairs(enabled_list) do
            if pattern == "*" or pattern == id then
                is_enabled = true
                break
            end
        end
        if is_enabled then
            enabled[id] = adapter
        end
    end

    return enabled
end

function AdapterLoader.fetchRemoteRegistry(repo_url)
    local registry_url = repo_url:gsub("/$", "") .. "/adapters.json"
    local response, err = Http.get(registry_url)
    if not response or response.status ~= 200 then
        return nil, err or "Failed to fetch registry"
    end

    local JSON = require("json")
    local ok, data = pcall(JSON.decode, response.body)
    if not ok then
        return nil, "Invalid JSON in registry"
    end

    return data, nil
end

function AdapterLoader.downloadAdapter(repo_url, adapter_info)
    local file_url = repo_url:gsub("/$", "") .. "/" .. adapter_info.file
    local filepath = Storage.getAdaptersDir() .. "/" .. adapter_info.id .. ".lua"

    local success, err = Http.downloadFile(file_url, filepath)
    if not success then
        return false, err
    end

    local adapter, load_err = AdapterLoader.loadAdapterFromFile(filepath)
    if not adapter then
        Storage.deleteFile(filepath)
        return false, load_err
    end

    AdapterLoader.adapters[adapter.id] = adapter

    local registry = AdapterLoader.registry or AdapterLoader.loadRegistry()
    local found = false
    for i, info in ipairs(registry.adapters) do
        if info.id == adapter_info.id then
            registry.adapters[i] = adapter_info
            found = true
            break
        end
    end
    if not found then
        table.insert(registry.adapters, adapter_info)
    end
    AdapterLoader.saveRegistry()

    return true, nil
end

function AdapterLoader.removeAdapter(adapter_id)
    local adapter = AdapterLoader.adapters[adapter_id]
    if not adapter then
        return false, "Adapter not found"
    end

    if adapter._filepath and adapter._filepath:match(Storage.getAdaptersDir()) then
        Storage.deleteFile(adapter._filepath)
    end

    AdapterLoader.adapters[adapter_id] = nil

    local registry = AdapterLoader.registry or AdapterLoader.loadRegistry()
    for i, info in ipairs(registry.adapters) do
        if info.id == adapter_id then
            table.remove(registry.adapters, i)
            break
        end
    end
    AdapterLoader.saveRegistry()

    return true, nil
end

return AdapterLoader
