-- webnovel/lib/downloadmanager.lua — SimpleUI WebNovel module
local Storage = require("webnovel/lib/storage")
local Http = require("webnovel/lib/http")
local ContentCleaner = require("webnovel/lib/contentcleaner")
local LibraryManager = require("webnovel/lib/librarymanager")
local AuthManager = require("webnovel/lib/authmanager")
local logger = require("logger")

local DownloadManager = {
    queue = {},
    is_running = false,
    current_task = nil,
    on_progress = nil,
    on_complete = nil,
    on_error = nil,
    cancelled = false,
    network_paused = false,
    adapter_loader = nil,
    callbacks = nil,
    background_queue = {},
    background_running = false,
    background_network_paused = false,
    background_callbacks = nil,
}

local DEFAULT_SETTINGS = {
    concurrency = 1,
    max_retries = 3,
    retry_delay_ms = 1000,
    default_delay_ms = 500,
}

function DownloadManager.reset()
    DownloadManager.queue = {}
    DownloadManager.is_running = false
    DownloadManager.current_task = nil
    DownloadManager.cancelled = false
    DownloadManager.network_paused = false
    DownloadManager.adapter_loader = nil
    DownloadManager.callbacks = nil
    DownloadManager.background_queue = {}
    DownloadManager.background_running = false
    DownloadManager.background_network_paused = false
    DownloadManager.background_callbacks = nil
end

local function isNetworkReady()
    local ok_nm, NetworkMgr = pcall(require, "ui/network/manager")
    if not ok_nm or not NetworkMgr then
        return true
    end

    local connection_checked = false
    local connection_ready = false

    if NetworkMgr.isOnline then
        connection_checked = true
        local ok, value = pcall(function()
            return NetworkMgr:isOnline()
        end)
        connection_ready = connection_ready or (ok and value == true)
    end

    if NetworkMgr.isConnected then
        connection_checked = true
        local ok, value = pcall(function()
            return NetworkMgr:isConnected()
        end)
        connection_ready = connection_ready or (ok and value == true)
    end

    if connection_checked then
        return connection_ready
    end

    if NetworkMgr.isWifiOn then
        local ok, value = pcall(function()
            return NetworkMgr:isWifiOn()
        end)
        return ok and value == true
    end

    return true
end

local function isNetworkError(err)
    local msg = tostring(err or ""):lower()
    return msg:find("network", 1, true) ~= nil
        or msg:find("timeout", 1, true) ~= nil
        or msg:find("closed", 1, true) ~= nil
        or msg:find("refused", 1, true) ~= nil
        or msg:find("unreachable", 1, true) ~= nil
        or msg:find("host", 1, true) ~= nil
        or msg:find("dns", 1, true) ~= nil
end

local function hasPendingForegroundTask()
    for _, task in ipairs(DownloadManager.queue) do
        if task.status == "pending" then
            return true
        end
    end
    return false
end

local function hasPendingBackgroundTask()
    for _, task in ipairs(DownloadManager.background_queue) do
        if task.status == "pending" then
            return true
        end
    end
    return false
end

local function pauseForeground(task)
    if task and task.status == "downloading" then
        task.status = "pending"
    end
    DownloadManager.current_task = nil
    DownloadManager.is_running = false
    DownloadManager.network_paused = true
end

local function pauseBackground(task)
    if task and task.status == "downloading" then
        task.status = "pending"
    end
    DownloadManager.background_running = false
    DownloadManager.background_network_paused = true
    Storage.saveDownloadQueue(DownloadManager.background_queue)
end

function DownloadManager.addTask(task)
    table.insert(DownloadManager.queue, {
        adapter_id = task.adapter_id,
        novel_id = task.novel_id,
        chapter_id = task.chapter_id,
        chapter_title = task.chapter_title,
        retries = 0,
        status = "pending",
    })
end

function DownloadManager.addChapters(adapter_id, novel_id, chapters, force)
    for _, chapter in ipairs(chapters) do
        -- Skip chapters that are already downloaded on disk (unless force)
        local chapter_path = LibraryManager.getChapterPath(adapter_id, novel_id, chapter.id)
        if force or not Storage.fileExists(chapter_path) then
            DownloadManager.addTask({
                adapter_id = adapter_id,
                novel_id = novel_id,
                chapter_id = chapter.id,
                chapter_title = chapter.title,
            })
        else
            -- Ensure it's tracked as downloaded in the library
            LibraryManager.markChapterDownloaded(adapter_id, novel_id, chapter.id)
        end
    end
end

function DownloadManager.getQueueSize()
    return #DownloadManager.queue
end

function DownloadManager.getProgress()
    local total = 0
    local completed = 0
    local failed = 0

    for _, task in ipairs(DownloadManager.queue) do
        total = total + 1
        if task.status == "completed" then
            completed = completed + 1
        elseif task.status == "failed" then
            failed = failed + 1
        end
    end

    return {
        total = total,
        completed = completed,
        failed = failed,
        current = DownloadManager.current_task,
    }
end

function DownloadManager.downloadChapter(adapter, novel_id, chapter_id)
    local session = AuthManager.getSession(adapter.id)
    local cookies = session and session.type == "cookie" and session.data or nil

    local content, err = adapter:getChapterContent(chapter_id)
    if not content then
        logger.info("Failed to get chapter content", err)
        return nil, err or "Failed to get chapter content"
    end

    local clean_html = ContentCleaner.clean(content.content_html)
    local chapter_path = LibraryManager.getChapterPath(adapter.id, novel_id, chapter_id)

    Storage.ensureDir(chapter_path:match("(.+)/[^/]+$"))

    if not Storage.writeFile(chapter_path, clean_html) then
        logger.err("DownloadManager: Failed to write chapter file path=", chapter_path)
        return nil, "Failed to write chapter file"
    end

    LibraryManager.markChapterDownloaded(adapter.id, novel_id, chapter_id)

    return {
        title = content.title,
        path = chapter_path,
    }, nil
end

function DownloadManager.processNextTask(AdapterLoader)
    if DownloadManager.cancelled then
        DownloadManager.is_running = false
        return
    end

    if not isNetworkReady() then
        pauseForeground()
        return
    end

    DownloadManager.network_paused = false

    local next_task = nil

    for _, task in ipairs(DownloadManager.queue) do
        if task.status == "pending" then
            next_task = task
            break
        end
    end

    if not next_task then
        DownloadManager.is_running = false
        if DownloadManager.on_complete then
            DownloadManager.on_complete(DownloadManager.getProgress())
        end
        return
    end

    DownloadManager.current_task = next_task
    next_task.status = "downloading"

    -- Yield to event loop first so the UI can repaint progress *before*
    -- we block on the synchronous HTTP request.  This is the key fix for
    -- the "stuck at 0/n" bug — without this yield the InfoMessage never
    -- gets a chance to redraw.
    local UIManager = require("ui/uimanager")
    UIManager:scheduleIn(0.01, function()
        if DownloadManager.cancelled then
            DownloadManager.is_running = false
            return
        end

        local adapter = AdapterLoader.getAdapter(next_task.adapter_id)
        if not adapter then
            next_task.status = "failed"
            next_task.error = "Adapter not found"
            if DownloadManager.on_error then
                DownloadManager.on_error(next_task, "Adapter not found")
            end
            DownloadManager.processNextTask(AdapterLoader)
            return
        end

        local result, err = DownloadManager.downloadChapter(adapter, next_task.novel_id, next_task.chapter_id)
        if result then
            next_task.status = "completed"
        else
            if not isNetworkReady() or isNetworkError(err) then
                logger.info("DownloadManager: Pausing foreground download until network is ready", err)
                pauseForeground(next_task)
                return
            end

            logger.err("DownloadManager: err", err)
            next_task.retries = next_task.retries + 1
            if next_task.retries < DEFAULT_SETTINGS.max_retries then
                next_task.status = "pending"
                logger.info("DownloadManager: Retry", next_task.chapter_id, "attempt", next_task.retries)
            else
                next_task.status = "failed"
                next_task.error = err
                if DownloadManager.on_error then
                    DownloadManager.on_error(next_task, err)
                end
            end
        end

        -- Fire progress callback *after* the download so the count reflects
        -- the just-completed chapter.
        if DownloadManager.on_progress then
            DownloadManager.on_progress(DownloadManager.getProgress())
        end

        local delay = DEFAULT_SETTINGS.default_delay_ms
        if adapter.rate_limit and adapter.rate_limit.delay_between_chapters_ms then
            delay = adapter.rate_limit.delay_between_chapters_ms
        end

        UIManager:scheduleIn(delay / 1000, function()
            DownloadManager.processNextTask(AdapterLoader)
        end)
    end)
end

function DownloadManager.start(AdapterLoader, callbacks)
    if DownloadManager.is_running then
        return false
    end

    DownloadManager.adapter_loader = AdapterLoader
    DownloadManager.callbacks = callbacks
    DownloadManager.on_progress = callbacks and callbacks.on_progress
    DownloadManager.on_complete = callbacks and callbacks.on_complete
    DownloadManager.on_error = callbacks and callbacks.on_error
    DownloadManager.cancelled = false
    DownloadManager.is_running = true

    DownloadManager.processNextTask(AdapterLoader)
    return true
end

function DownloadManager.cancel()
    DownloadManager.cancelled = true
end

function DownloadManager.isRunning()
    return DownloadManager.is_running
end

function DownloadManager.downloadInBackground(adapter_id, novel_id, chapters, callbacks)
    for _, chapter in ipairs(chapters) do
        -- Skip chapters already downloaded on disk
        local chapter_path = LibraryManager.getChapterPath(adapter_id, novel_id, chapter.id)
        if not Storage.fileExists(chapter_path) then
            table.insert(DownloadManager.background_queue, {
                adapter_id = adapter_id,
                novel_id = novel_id,
                chapter_id = chapter.id,
                chapter_title = chapter.title,
                retries = 0,
                status = "pending",
            })
        else
            LibraryManager.markChapterDownloaded(adapter_id, novel_id, chapter.id)
        end
    end

    Storage.saveDownloadQueue(DownloadManager.background_queue)
    DownloadManager.background_callbacks = callbacks

    if not DownloadManager.background_running then
        DownloadManager.processBackgroundQueue()
    end
end

function DownloadManager.processBackgroundQueue()
    local UIManager = require("ui/uimanager")
    local AdapterLoader = require("webnovel/lib/adapterloader")

    DownloadManager.background_running = true

    if DownloadManager.cancelled then
        DownloadManager.background_running = false
        return
    end

    if not isNetworkReady() then
        pauseBackground()
        return
    end

    DownloadManager.background_network_paused = false

    local next_task = nil
    for _, task in ipairs(DownloadManager.background_queue) do
        if task.status == "pending" then
            next_task = task
            break
        end
    end

    if not next_task then
        DownloadManager.background_running = false
        Storage.saveDownloadQueue({})
        if DownloadManager.background_callbacks and DownloadManager.background_callbacks.on_complete then
            DownloadManager.background_callbacks.on_complete(DownloadManager.getBackgroundProgress())
        end
        return
    end

    next_task.status = "downloading"

    local adapter = AdapterLoader.getAdapter(next_task.adapter_id)
    if not adapter then
        next_task.status = "failed"
        next_task.error = "Adapter not found"
        Storage.saveDownloadQueue(DownloadManager.background_queue)
        UIManager:scheduleIn(0.1, function()
            DownloadManager.processBackgroundQueue()
        end)
        return
    end

    local result, err = DownloadManager.downloadChapter(adapter, next_task.novel_id, next_task.chapter_id)

    if result then
        next_task.status = "completed"
    else
        if not isNetworkReady() or isNetworkError(err) then
            logger.info("DownloadManager: Pausing background download until network is ready", err)
            pauseBackground(next_task)
            return
        end

        next_task.retries = next_task.retries + 1
        if next_task.retries < DEFAULT_SETTINGS.max_retries then
            next_task.status = "pending"
        else
            next_task.status = "failed"
            next_task.error = err
        end
    end

    Storage.saveDownloadQueue(DownloadManager.background_queue)

    local delay = DEFAULT_SETTINGS.default_delay_ms / 1000
    if adapter.rate_limit and adapter.rate_limit.delay_between_chapters_ms then
        delay = adapter.rate_limit.delay_between_chapters_ms / 1000
    end

    UIManager:scheduleIn(delay, function()
        DownloadManager.processBackgroundQueue()
    end)
end

function DownloadManager.getBackgroundProgress()
    local total = 0
    local completed = 0
    local failed = 0

    for _, task in ipairs(DownloadManager.background_queue) do
        total = total + 1
        if task.status == "completed" then
            completed = completed + 1
        elseif task.status == "failed" then
            failed = failed + 1
        end
    end

    return {
        total = total,
        completed = completed,
        failed = failed,
    }
end

function DownloadManager.resumeBackgroundDownloads(callbacks)
    local queue = Storage.loadDownloadQueue()

    if #queue == 0 then
        return false
    end

    DownloadManager.background_queue = queue
    DownloadManager.background_callbacks = callbacks

    if not DownloadManager.background_running then
        DownloadManager.processBackgroundQueue()
    end

    return true
end

function DownloadManager.onNetworkDisconnected()
    for _, task in ipairs(DownloadManager.queue) do
        if task.status == "downloading" then
            task.status = "pending"
        end
    end
    if DownloadManager.is_running then
        DownloadManager.network_paused = true
    end
    DownloadManager.current_task = nil
    DownloadManager.is_running = false

    for _, task in ipairs(DownloadManager.background_queue) do
        if task.status == "downloading" then
            task.status = "pending"
        end
    end
    if DownloadManager.background_running then
        DownloadManager.background_network_paused = true
    end
    DownloadManager.background_running = false
    Storage.saveDownloadQueue(DownloadManager.background_queue)
end

function DownloadManager.onNetworkConnected()
    if not isNetworkReady() then
        return
    end

    if DownloadManager.network_paused and not DownloadManager.is_running
        and DownloadManager.adapter_loader and hasPendingForegroundTask() then
        DownloadManager.network_paused = false
        DownloadManager.cancelled = false
        DownloadManager.is_running = true
        DownloadManager.processNextTask(DownloadManager.adapter_loader)
    end

    if DownloadManager.background_network_paused and not DownloadManager.background_running
        and hasPendingBackgroundTask() then
        DownloadManager.background_network_paused = false
        DownloadManager.cancelled = false
        DownloadManager.processBackgroundQueue()
    end
end

return DownloadManager
