-- module_webnovel.lua — Simple UI
-- Homescreen module and native-widget UI for WebNovel.

local Blitbuffer      = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device          = require("device")
local Font            = require("ui/font")
local FrameContainer  = require("ui/widget/container/framecontainer")
local Geom            = require("ui/geometry")
local GestureRange    = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan  = require("ui/widget/horizontalspan")
local ImageWidget     = require("ui/widget/imagewidget")
local InputContainer  = require("ui/widget/container/inputcontainer")
local OverlapGroup    = require("ui/widget/overlapgroup")
local TextBoxWidget   = require("ui/widget/textboxwidget")
local TextWidget      = require("ui/widget/textwidget")
local VerticalGroup   = require("ui/widget/verticalgroup")
local VerticalSpan    = require("ui/widget/verticalspan")
local UIManager       = require("ui/uimanager")
local Screen          = Device.screen
local lfs             = require("libs/libkoreader-lfs")
local logger          = require("logger")
local _               = require("sui_i18n").translate
local Config          = require("sui_config")
local UI              = require("sui_core")

local PAD          = UI.PAD
local CLR_TEXT_SUB = UI.CLR_TEXT_SUB

local _BASE_COVER_W   = Screen:scaleBySize(75)
local _BASE_COVER_H   = Screen:scaleBySize(112)
local _BASE_LABEL_GAP = Screen:scaleBySize(4)
local _BASE_LABEL_FS  = Screen:scaleBySize(8)
local _BASE_EMPTY_H   = Screen:scaleBySize(36)
local _BASE_EMPTY_FS  = Screen:scaleBySize(10)
local _BASE_BADGE_SZ  = Screen:scaleBySize(16)
local _BASE_BADGE_FS  = Screen:scaleBySize(6)

local _CLR_COVER_BORDER = Blitbuffer.COLOR_BLACK
local _CLR_COVER_BG     = Blitbuffer.gray(0.88)

local MAX_NOVELS = 5

local M = {}

M.id          = "webnovel"
M.name        = _("WebNovel")
M.label       = _("WebNovel")
M.enabled_key = "webnovel"
M.default_on  = false

local function toast(text, timeout)
    local InfoMessage = require("ui/widget/infomessage")
    local widget = InfoMessage:new{ text = text, timeout = timeout or 3 }
    UIManager:show(widget)
    return widget
end

local function nativeMenuAttrs(title, item_table)
    return {
        name = "webnovel",
        title = title,
        item_table = item_table,
        covers_fullscreen = true,
        is_borderless = true,
        is_popout = false,
        title_bar_fm_style = true,
        width = Screen:getWidth(),
        height = UI.getContentHeight(),
        y = UI.getContentTop(),
        _navbar_height_reduced = true,
    }
end

local function getDims(scale)
    scale = scale or 1.0
    local label_fs = math.max(6, math.floor(_BASE_LABEL_FS * scale))
    local line_h   = math.floor(1.3 * label_fs + 0.5)
    return {
        cover_w  = math.floor(_BASE_COVER_W * scale),
        cover_h  = math.floor(_BASE_COVER_H * scale),
        label_fs = label_fs,
        line_h   = line_h,
        label_gap = math.max(1, math.floor(_BASE_LABEL_GAP * scale)),
        cell_h   = math.floor(_BASE_COVER_H * scale) + math.max(1, math.floor(_BASE_LABEL_GAP * scale)) + 2 * line_h,
        empty_h  = math.max(16, math.floor(_BASE_EMPTY_H * scale)),
        empty_fs = math.max(7, math.floor(_BASE_EMPTY_FS * scale)),
        badge_sz = math.max(6, math.floor(_BASE_BADGE_SZ * scale)),
        badge_fs = math.max(5, math.floor(_BASE_BADGE_FS * scale)),
    }
end

local function lib(name)
    return require("webnovel/lib/" .. name)
end

local function ensureBackend()
    local Storage = lib("storage")
    pcall(Storage.ensureDataDirs)
    local AdapterLoader = lib("adapterloader")
    if not next(AdapterLoader.getAllAdapters()) then
        pcall(AdapterLoader.loadAll)
    end
    return Storage, AdapterLoader, lib("librarymanager")
end

local function downloadedCount(novel)
    return (type(novel.downloaded_chapters) == "table") and #novel.downloaded_chapters or 0
end

local function getEpubPath(novel)
    local LibraryManager = lib("librarymanager")
    return LibraryManager.getEpubPath(novel.adapter_id, novel.novel_id)
end

local function openEpub(novel)
    local epub_path = getEpubPath(novel)
    if lfs.attributes(epub_path, "mode") ~= "file" then
        return false
    end
    local ReaderUI = require("apps/reader/readerui")
    ReaderUI:showReader(epub_path)
    return true
end

local function maybeDownloadCover(adapter_id, novel_id, cover_url)
    if not cover_url or cover_url == "" then return end
    local Storage = lib("storage")
    local cover_path = Storage.getCoverPath(adapter_id, novel_id)
    if lfs.attributes(cover_path, "mode") == "file" then return cover_path end
    local Http = lib("http")
    local ok, err = Http.downloadFile(cover_url, cover_path)
    if not ok then
        logger.warn("simpleui webnovel: cover download failed:", tostring(err))
        return nil
    end
    return cover_path
end

local function saveMetadata(adapter, novel, info, chapters)
    local LibraryManager = lib("librarymanager")
    local downloaded = {}
    for _, id in ipairs(novel.downloaded_chapters or {}) do downloaded[id] = true end
    local meta_chapters = {}
    for _, ch in ipairs(chapters or {}) do
        meta_chapters[#meta_chapters + 1] = {
            id = ch.id,
            title = ch.title,
            url = ch.url,
            index = ch.index,
            downloaded = downloaded[ch.id] == true,
        }
    end
    LibraryManager.saveNovelMetadata(adapter.id, novel.novel_id, {
        title = novel.title or (info and info.title),
        author = novel.author or (info and info.author),
        language = adapter.language or "en",
        description = info and info.description,
        cover_url = info and info.cover_url,
        chapters = meta_chapters,
    })
end

--- Return the chapter list from cached metadata, or nil if not cached.
local function getCachedChapterList(adapter_id, novel_id)
    local LibraryManager = lib("librarymanager")
    local meta = LibraryManager.getNovelMetadata(adapter_id, novel_id)
    if meta and type(meta.chapters) == "table" and #meta.chapters > 0 then
        return meta.chapters
    end
    return nil
end

--- Fetch chapter list from adapter and cache it in metadata.
--- Returns the chapter list.
local function fetchAndCacheChapterList(adapter, novel)
    local chapters = adapter:getChapterList(novel.novel_id) or {}
    if #chapters > 0 then
        -- Pass existing metadata as info so fields like cover_url are preserved
        local LibraryManager = lib("librarymanager")
        local existing_meta = LibraryManager.getNovelMetadata(adapter.id, novel.novel_id)
        saveMetadata(adapter, novel, existing_meta, chapters)
        LibraryManager.updateNovel(novel.adapter_id, novel.novel_id, {
            total_chapters = #chapters,
        })
    end
    return chapters
end

local function markMetadataDownloaded(novel)
    local LibraryManager = lib("librarymanager")
    local meta = LibraryManager.getNovelMetadata(novel.adapter_id, novel.novel_id)
    if not meta or type(meta.chapters) ~= "table" then return end
    local downloaded = {}
    for _, id in ipairs(novel.downloaded_chapters or {}) do downloaded[id] = true end
    for _, ch in ipairs(meta.chapters) do
        ch.downloaded = downloaded[ch.id] == true
    end
    LibraryManager.saveNovelMetadata(novel.adapter_id, novel.novel_id, meta)
end

local function generateEpub(novel)
    markMetadataDownloaded(novel)
    local EpubGenerator = lib("epubgenerator")
    return EpubGenerator.generate(novel.adapter_id, novel.novel_id)
end

local function requireLoginIfNeeded(adapter, continuation)
    local AuthManager = lib("authmanager")
    if not adapter.requires_auth or AuthManager.isLoggedIn(adapter.id) then
        continuation()
        return
    end

    local InputDialog = require("ui/widget/inputdialog")
    local user_dialog
    user_dialog = InputDialog:new{
        title = string.format(_("Login to %s"), adapter.name or adapter.id),
        input = "",
        input_hint = _("Username or email"),
        buttons = {{
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(user_dialog) end },
            {
                text = _("Next"),
                callback = function()
                    local username = user_dialog:getInputText()
                    if username == "" then return end
                    UIManager:close(user_dialog)
                    local pass_dialog
                    pass_dialog = InputDialog:new{
                        title = _("Password"),
                        input = "",
                        input_type = "password",
                        buttons = {{
                            { text = _("Cancel"), id = "close", callback = function() UIManager:close(pass_dialog) end },
                            {
                                text = _("Login"),
                                callback = function()
                                    local password = pass_dialog:getInputText()
                                    if password == "" then return end
                                    UIManager:close(pass_dialog)
                                    local ok, err = AuthManager.login(adapter, username, password)
                                    if not ok then
                                        toast(_("Login failed: ") .. tostring(err), 4)
                                        return
                                    end
                                    toast(_("Login saved."), 2)
                                    continuation()
                                end,
                            },
                        }},
                    }
                    UIManager:show(pass_dialog)
                    pass_dialog:onShowKeyboard()
                end,
            },
        }},
    }
    UIManager:show(user_dialog)
    user_dialog:onShowKeyboard()
end

local function downloadChapters(novel, start_index, end_index, background, force)
    local Storage, AdapterLoader, LibraryManager = ensureBackend()
    local adapter = AdapterLoader.getAdapter(novel.adapter_id)
    if not adapter then
        toast(_("Adapter not found."), 3)
        return
    end

    requireLoginIfNeeded(adapter, function()
        -- Use cached chapter list; only fetch from network if not yet cached
        local chapters = getCachedChapterList(novel.adapter_id, novel.novel_id)
        if not chapters then
            toast(_("Fetching chapter list..."), 2)
            chapters = fetchAndCacheChapterList(adapter, novel)
        end
        if #chapters == 0 then
            toast(_("No chapters found."), 3)
            return
        end

        start_index = math.max(1, tonumber(start_index) or 1)
        end_index = math.min(#chapters, tonumber(end_index) or #chapters)
        if end_index < start_index then
            toast(_("Invalid chapter range."), 3)
            return
        end

        local selected = {}
        for _, ch in ipairs(chapters) do
            local idx = tonumber(ch.index) or (#selected + 1)
            if idx >= start_index and idx <= end_index then
                selected[#selected + 1] = ch
            end
        end
        if #selected == 0 then
            toast(_("No chapters in range."), 3)
            return
        end

        Storage.ensureDataDirs()

        local DownloadManager = lib("downloadmanager")
        local function complete()
            local fresh = LibraryManager.findNovel(novel.adapter_id, novel.novel_id) or novel
            local epub_path, err = generateEpub(fresh)
            if epub_path then
                toast(_("Download complete. EPUB generated."), 4)
            else
                toast(_("Download complete, EPUB failed: ") .. tostring(err), 5)
            end
        end

        if background then
            DownloadManager.downloadInBackground(novel.adapter_id, novel.novel_id, selected, {
                on_complete = complete,
            })
            toast(_("Download started in background."), 3)
            return
        end

        DownloadManager.reset()
        DownloadManager.addChapters(novel.adapter_id, novel.novel_id, selected, force)
        local queue_size = DownloadManager.getQueueSize()
        if queue_size == 0 then
            -- All chapters already downloaded, just regenerate EPUB
            complete()
            return
        end

        -- Show a brief start notification instead of a persistent modal
        toast(string.format(_("Downloading %d chapters…"), queue_size), 2)

        -- Track which percentage milestones have been shown to avoid duplicates
        local milestones = { 20, 40, 60, 80 }
        local shown_milestones = {}

        DownloadManager.start(AdapterLoader, {
            on_progress = function(p)
                -- Only notify at percentage milestones (20/40/60/80%) to
                -- avoid screen flicker from per-chapter repaints on e-ink.
                if p.total > 0 then
                    local pct = math.floor(p.completed * 100 / p.total)
                    for _i, m in ipairs(milestones) do
                        if pct >= m and not shown_milestones[m] then
                            shown_milestones[m] = true
                            toast(string.format(_("%d%% downloaded"), m), 1)
                            break -- show one milestone at a time
                        end
                    end
                end
            end,
            on_complete = function()
                complete()
            end,
            on_error = function(_task, err)
                logger.warn("simpleui webnovel: chapter download failed:", tostring(err))
            end,
        })
    end)
end

local function showRangeDialog(novel)
    local InputDialog = require("ui/widget/inputdialog")
    local dlg
    dlg = InputDialog:new{
        title = _("Download range"),
        input = "1-10",
        input_hint = _("Start-End  (add ! to force redownload)"),
        buttons = {{
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dlg) end },
            {
                text = _("Download"),
                callback = function()
                    local text = dlg:getInputText()
                    -- Trailing "!" means force-redownload (skip existing files)
                    local force = text:match("!%s*$") ~= nil
                    text = text:gsub("!%s*$", "")
                    local a, b = text:match("^(%d+)%s*[%-%:]%s*(%d+)$")
                    if not a then a, b = text:match("^(%d+)%s+(%d+)$") end
                    if not a then
                        toast(_("Use a range like 1-10 or 1-10! to force redownload."), 3)
                        return
                    end
                    UIManager:close(dlg)
                    downloadChapters(novel, tonumber(a), tonumber(b), false, force)
                end,
            },
        }},
    }
    UIManager:show(dlg)
    dlg:onShowKeyboard()
end

local function quickStart(novel)
    local ButtonDialog = require("ui/widget/buttondialog")
    local dlg
    dlg = ButtonDialog:new{
        title = novel.title or _("WebNovel"),
        buttons = {
            {{
                text = _("Download first 10 chapters"),
                callback = function()
                    UIManager:close(dlg)
                    downloadChapters(novel, 1, 10, false)
                end,
            }},
            {{
                text = _("Download range"),
                callback = function()
                    UIManager:close(dlg)
                    showRangeDialog(novel)
                end,
            }},
            {{ text = _("Cancel"), callback = function() UIManager:close(dlg) end }},
        },
    }
    UIManager:show(dlg)
end

local function showStatusDialog(novel)
    local ButtonDialog = require("ui/widget/buttondialog")
    local LibraryManager = lib("librarymanager")
    local statuses = {
        { "reading", _("Reading") },
        { "plan_to_read", _("Plan to read") },
        { "completed", _("Completed") },
        { "dropped", _("Dropped") },
    }
    local buttons = {}
    local dlg
    for _, pair in ipairs(statuses) do
        local id, label = pair[1], pair[2]
        buttons[#buttons + 1] = {{
            text = ((novel.status == id) and "✓ " or "  ") .. label,
            callback = function()
                LibraryManager.setNovelStatus(novel.adapter_id, novel.novel_id, id)
                UIManager:close(dlg)
            end,
        }}
    end
    buttons[#buttons + 1] = {{ text = _("Cancel"), callback = function() UIManager:close(dlg) end }}
    dlg = ButtonDialog:new{ title = _("Set status"), buttons = buttons }
    UIManager:show(dlg)
end

local function showQuickActions(novel)
    local ButtonDialog = require("ui/widget/buttondialog")
    local LibraryManager = lib("librarymanager")
    local dlg
    dlg = ButtonDialog:new{
        title = novel.title or _("WebNovel"),
        buttons = {
            {{
                text = _("Continue Reading"),
                callback = function()
                    UIManager:close(dlg)
                    if not openEpub(novel) then quickStart(novel) end
                end,
            }},
            {{
                text = _("Download More"),
                callback = function()
                    UIManager:close(dlg)
                    showRangeDialog(novel)
                end,
            }},
            {{
                text = _("Refresh Chapters"),
                callback = function()
                    UIManager:close(dlg)
                    local _Storage, AdapterLoader = ensureBackend()
                    local adapter = AdapterLoader.getAdapter(novel.adapter_id)
                    if not adapter then
                        toast(_("Adapter not found."), 3)
                        return
                    end
                    requireLoginIfNeeded(adapter, function()
                        toast(_("Fetching chapter list..."), 2)
                        UIManager:scheduleIn(0.1, function()
                            local chapters = fetchAndCacheChapterList(adapter, novel)
                            toast(string.format(_("Updated: %d chapters."), #chapters), 3)
                        end)
                    end)
                end,
            }},
            {{
                text = _("Set Status"),
                callback = function()
                    UIManager:close(dlg)
                    showStatusDialog(novel)
                end,
            }},
            {{
                text = _("Remove"),
                callback = function()
                    LibraryManager.removeNovel(novel.adapter_id, novel.novel_id)
                    UIManager:close(dlg)
                    toast(_("Removed from WebNovel library."), 2)
                end,
            }},
            {{ text = _("Cancel"), callback = function() UIManager:close(dlg) end }},
        },
    }
    UIManager:show(dlg)
end

local function addNovel(adapter, info)
    local LibraryManager = lib("librarymanager")
    maybeDownloadCover(adapter.id, info.id, info.cover_url)
    local novel = LibraryManager.addNovel({
        adapter_id = adapter.id,
        novel_id = info.id,
        title = info.title,
        author = info.author,
        cover_path = lib("storage").getCoverPath(adapter.id, info.id),
        total_chapters = info.chapter_count or 0,
    })
    LibraryManager.updateNovel(adapter.id, info.id, { status = "reading" })
    local chapters = adapter:getChapterList(info.id) or {}
    saveMetadata(adapter, novel, info, chapters)
    return LibraryManager.findNovel(adapter.id, info.id) or novel
end

local function showNovelDetail(adapter, result_or_info)
    local info = result_or_info
    local full = adapter:getNovelInfo(result_or_info.id or result_or_info.url)
    if full then info = full end

    local ButtonDialog = require("ui/widget/buttondialog")
    local title = string.format("%s\n%s\n%s: %s\n%s: %s",
        info.title or _("Untitled"),
        info.author or "",
        _("Adapter"), adapter.name or adapter.id,
        _("Chapters"), tostring(info.chapter_count or "?"))
    local dlg
    dlg = ButtonDialog:new{
        title = title,
        buttons = {
            {{
                text = _("Add to Library"),
                callback = function()
                    UIManager:close(dlg)
                    addNovel(adapter, info)
                    toast(_("Added to WebNovel library."), 2)
                end,
            }},
            {{
                text = _("Download All"),
                callback = function()
                    UIManager:close(dlg)
                    local novel = addNovel(adapter, info)
                    downloadChapters(novel, 1, info.chapter_count or 999999, false)
                end,
            }},
            {{
                text = _("Download Range"),
                callback = function()
                    UIManager:close(dlg)
                    local novel = addNovel(adapter, info)
                    showRangeDialog(novel)
                end,
            }},
            {{ text = _("Cancel"), callback = function() UIManager:close(dlg) end }},
        },
    }
    UIManager:show(dlg)
end

local function showNativeMenu(title, item_table, on_select, on_hold)
    local Menu = require("ui/widget/menu")
    local menu
    local attrs = nativeMenuAttrs(title, item_table)
    attrs.onMenuSelect = function(self_menu, item)
        if on_select then
            on_select(self_menu, item, menu)
        elseif item.callback then
            item.callback(self_menu)
        end
    end
    attrs.onMenuHold = on_hold
    menu = Menu:new(attrs)
    UIManager:show(menu)
    return menu
end

local showSearchDialog
local showURLDialog

local function searchMenuTitle(keyword)
    if keyword and keyword ~= "" then
        return string.format(_("Search: %s"), keyword)
    end
    return _("Search WebNovel")
end

local function buildSearchMenu(keyword, results, searched)
    results = results or {}
    local item_table = {}
    item_table[#item_table + 1] = {
        text = (keyword and keyword ~= "") and string.format(_("Search: %s"), keyword) or _("Enter search keyword"),
        mandatory = _("Novel title or author"),
        _search_entry = true,
        keep_menu_open = true,
        callback = function(self_menu)
            showSearchDialog(self_menu, keyword)
        end,
    }

    if searched then
        if #results == 0 then
            item_table[#item_table + 1] = {
                text = _("No results found."),
                enabled = false,
            }
            return item_table
        end
        item_table[#item_table + 1] = {
            text = string.format(_("Results (%d)"), #results),
            enabled = false,
        }
    else
        item_table[#item_table + 1] = {
            text = _("Tap the search row above to enter a keyword."),
            enabled = false,
        }
        return item_table
    end

    for _, r in ipairs(results) do
        item_table[#item_table + 1] = {
            text = r.title or _("Untitled"),
            mandatory = string.format("%s  %s", r.author or "", r.adapter_name or ""),
            _adapter = r._adapter,
            _result = r,
        }
    end
    return item_table
end

local function refreshSearchMenu(menu, keyword, results, searched)
    if not menu then
        return showNativeMenu(searchMenuTitle(keyword), buildSearchMenu(keyword, results, searched), function(self_menu, item)
            if item._search_entry and item.callback then
                item.callback(self_menu)
            elseif item._adapter and item._result then
                showNovelDetail(item._adapter, item._result)
            end
        end)
    end
    menu:switchItemTable(searchMenuTitle(keyword), UI.resolveMenuItems(buildSearchMenu(keyword, results, searched)))
end

local function searchNovels(keyword, menu)
    local _Storage, AdapterLoader = ensureBackend()
    local results = {}
    for _, adapter in pairs(AdapterLoader.getEnabledAdapters()) do
        local ok, adapter_results = pcall(function() return adapter:search(keyword, 1) end)
        if ok and type(adapter_results) == "table" then
            for _, r in ipairs(adapter_results) do
                r._adapter = adapter
                r.adapter_id = adapter.id
                r.adapter_name = adapter.name
                results[#results + 1] = r
            end
        else
            logger.warn("simpleui webnovel: search failed for", adapter.id, tostring(adapter_results))
        end
    end
    refreshSearchMenu(menu, keyword, results, true)
end

showSearchDialog = function(menu, previous_keyword)
    local InputDialog = require("ui/widget/inputdialog")
    local dlg
    dlg = InputDialog:new{
        title = _("Search WebNovel"),
        input = previous_keyword or "",
        input_hint = _("Novel title or author"),
        buttons = {{
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dlg) end },
            {
                text = _("Search"),
                callback = function()
                    local keyword = dlg:getInputText()
                    if keyword == "" then return end
                    UIManager:close(dlg)
                    toast(_("Searching..."), 2)
                    UIManager:scheduleIn(0.1, function() searchNovels(keyword, menu) end)
                end,
            },
        }},
    }
    UIManager:show(dlg)
    dlg:onShowKeyboard()
end

local function urlMenuTitle(url)
    if url and url ~= "" then
        return _("Open from URL")
    end
    return _("Open from URL")
end

local function buildUrlMenu(url)
    return {
        {
            text = (url and url ~= "") and _("Enter URL") or _("Enter URL"),
            mandatory = url or "https://...",
            _url_entry = true,
            keep_menu_open = true,
            callback = function(self_menu)
                showURLDialog(self_menu, url)
            end,
        },
        {
            text = _("Tap the URL row above to paste or type a novel URL."),
            enabled = false,
        },
    }
end

local function refreshUrlMenu(menu, url)
    if menu then
        menu:switchItemTable(urlMenuTitle(url), UI.resolveMenuItems(buildUrlMenu(url)))
    end
end

showURLDialog = function(menu, previous_url)
    local InputDialog = require("ui/widget/inputdialog")
    local dlg
    dlg = InputDialog:new{
        title = _("Open from URL"),
        input = previous_url or "",
        input_hint = "https://...",
        buttons = {{
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dlg) end },
            {
                text = _("Open"),
                callback = function()
                    local url = dlg:getInputText()
                    if url == "" then return end
                    UIManager:close(dlg)
                    refreshUrlMenu(menu, url)
                    local _Storage, AdapterLoader = ensureBackend()
                    for _, adapter in pairs(AdapterLoader.getEnabledAdapters()) do
                        if url:find(adapter.url, 1, true) then
                            showNovelDetail(adapter, { id = url, url = url })
                            return
                        end
                    end
                    toast(_("No enabled adapter matches this URL."), 3)
                end,
            },
        }},
    }
    UIManager:show(dlg)
    dlg:onShowKeyboard()
end

local function buildLibraryMenu()
    local _Storage, _AdapterLoader, LibraryManager = ensureBackend()
    local novels = LibraryManager.getAllNovels()
    local item_table = {}
    if #novels == 0 then
        item_table[#item_table + 1] = {
            text = _("WebNovel library is empty."),
            enabled = false,
        }
        return item_table
    end
    for _, novel in ipairs(novels) do
        item_table[#item_table + 1] = {
            text = novel.title or _("Untitled"),
            mandatory = string.format("%s  %d/%d  %s",
                novel.author or "",
                downloadedCount(novel),
                tonumber(novel.total_chapters) or 0,
                novel.status or ""),
            _novel = novel,
            callback = function()
                if not openEpub(novel) then quickStart(novel) end
            end,
        }
    end
    return item_table
end

local function showLibraryMenu()
    local item_table = buildLibraryMenu()
    if #item_table == 1 and item_table[1].enabled == false then
        toast(_("WebNovel library is empty."), 3)
        return
    end
    showNativeMenu(_("My WebNovel Library"), item_table, function(_self, item)
            if not openEpub(item._novel) then quickStart(item._novel) end
        end, function(_self, item)
            showQuickActions(item._novel)
            return true
        end)
end

local function buildAdapterMenu()
    local _Storage, AdapterLoader = ensureBackend()
    local registry = AdapterLoader.registry or AdapterLoader.loadRegistry()
    local enabled_list = registry.enabled_adapters or { "*" }
    local enabled = {}
    for _, id in ipairs(enabled_list) do enabled[id] = true end
    local all_enabled = enabled["*"] == true
    local items = {}

    local function saveEnabled(adapter_id, on)
        registry.enabled_adapters = registry.enabled_adapters or { "*" }
        if all_enabled then
            registry.enabled_adapters = {}
            for id in pairs(AdapterLoader.getAllAdapters()) do registry.enabled_adapters[#registry.enabled_adapters + 1] = id end
            all_enabled = false
        end
        local found
        for i, id in ipairs(registry.enabled_adapters) do
            if id == adapter_id then found = i; break end
        end
        if on and not found then
            registry.enabled_adapters[#registry.enabled_adapters + 1] = adapter_id
        elseif not on and found then
            table.remove(registry.enabled_adapters, found)
        end
        AdapterLoader.saveRegistry()
    end

    for id, adapter in pairs(AdapterLoader.getAllAdapters()) do
        local is_on = all_enabled or enabled[id] == true
        items[#items + 1] = {
            text = (is_on and "✓ " or "  ") .. (adapter.name or id),
            keep_menu_open = true,
            callback = function()
                saveEnabled(id, not is_on)
            end,
        }
    end
    table.sort(items, function(a, b) return a.text < b.text end)

    items[#items + 1] = {
        text = _("Check for Updates"),
        callback = function()
            if not registry.repo_urls or #registry.repo_urls == 0 then
                toast(_("No adapter repositories configured."), 3)
                return
            end
            for _, repo_url in ipairs(registry.repo_urls) do
                local remote, err = AdapterLoader.fetchRemoteRegistry(repo_url)
                if remote and remote.adapters then
                    toast(string.format(_("Repository has %d adapters."), #remote.adapters), 4)
                else
                    toast(_("Update check failed: ") .. tostring(err), 4)
                end
            end
        end,
    }
    items[#items + 1] = {
        text = _("Add Repository URL"),
        callback = function()
            local InputDialog = require("ui/widget/inputdialog")
            local dlg
            dlg = InputDialog:new{
                title = _("Adapter repository URL"),
                input = "",
                buttons = {{
                    { text = _("Cancel"), id = "close", callback = function() UIManager:close(dlg) end },
                    {
                        text = _("Add"),
                        callback = function()
                            local url = dlg:getInputText()
                            if url == "" then return end
                            registry.repo_urls = registry.repo_urls or {}
                            registry.repo_urls[#registry.repo_urls + 1] = url
                            AdapterLoader.saveRegistry()
                            UIManager:close(dlg)
                            toast(_("Repository added."), 2)
                        end,
                    },
                }},
            }
            UIManager:show(dlg)
            dlg:onShowKeyboard()
        end,
    }
    return items
end

local function buildAuthMenu()
    local _Storage, AdapterLoader = ensureBackend()
    local AuthManager = lib("authmanager")
    local items = {}
    for id, adapter in pairs(AdapterLoader.getAllAdapters()) do
        if adapter.requires_auth then
            local session = AuthManager.getSession(id)
            items[#items + 1] = {
                text = string.format("%s: %s", adapter.name or id, session and _("Logged in") or _("Not logged in")),
                callback = function()
                    if AuthManager.isLoggedIn(id) then
                        AuthManager.logout(id)
                        toast(_("Logged out."), 2)
                    else
                        requireLoginIfNeeded(adapter, function() end)
                    end
                end,
            }
        end
    end
    if #items == 0 then
        items[#items + 1] = { text = _("No adapters require authentication."), enabled = false }
    end
    return items
end

local function showMenu(title, items)
    local menu
    local attrs = nativeMenuAttrs(title, UI.resolveMenuItems(items))
    attrs.onMenuSelect = function(self_menu, item)
            if item.sub_item_table or item._sui_lazy_fn then
                if item._sui_lazy_fn then
                    item.sub_item_table = UI.resolveMenuItems(item._sui_lazy_fn())
                    item._sui_lazy_fn = nil
                end
                self_menu.item_table.title = self_menu.title
                self_menu.item_table_stack[#self_menu.item_table_stack + 1] = self_menu.item_table
                self_menu:switchItemTable(item.text, UI.resolveMenuItems(item.sub_item_table))
            elseif item._search_entry and item.callback then
                item.callback(self_menu)
            elseif item._url_entry and item.callback then
                item.callback(self_menu)
            elseif item._adapter and item._result then
                showNovelDetail(item._adapter, item._result)
            elseif item.callback then
                item.callback(self_menu)
                if item.keep_menu_open then
                    self_menu:updateItems()
                else
                    UIManager:close(menu)
                end
            end
        end
    attrs.onMenuHold = function(_self, item)
            if item._novel then
                showQuickActions(item._novel)
                return true
            end
        end
    local Menu = require("ui/widget/menu")
    menu = Menu:new(attrs)
    UIManager:show(menu)
    return menu
end

local function buildLibraryMenuWithActions()
    local _Storage, _AdapterLoader, LibraryManager = ensureBackend()
    local novels = LibraryManager.getAllNovels()
    local item_table = {}

    -- Sub-menu at the top for Search, URL, Adapters, Auth
    item_table[#item_table + 1] = {
        text = _("☰ Menu"),
        sub_item_table = {
            { text = _("Search Novels"), sub_item_table_func = function() return buildSearchMenu() end },
            { text = _("Open from URL"), sub_item_table_func = function() return buildUrlMenu() end },
            { text = _("Manage Adapters"), sub_item_table_func = function() return buildAdapterMenu() end },
            { text = _("Authentication"), sub_item_table_func = function() return buildAuthMenu() end },
        },
    }

    -- Library items
    if #novels == 0 then
        item_table[#item_table + 1] = {
            text = _("Library is empty. Use ☰ Menu above to search or add novels."),
            enabled = false,
        }
    else
        for _, novel in ipairs(novels) do
            item_table[#item_table + 1] = {
                text = novel.title or _("Untitled"),
                mandatory = string.format("%s  %d/%d  %s",
                    novel.author or "",
                    downloadedCount(novel),
                    tonumber(novel.total_chapters) or 0,
                    novel.status or ""),
                _novel = novel,
                callback = function()
                    if not openEpub(novel) then quickStart(novel) end
                end,
            }
        end
    end
    return item_table
end

local function showWebNovelTab()
    ensureBackend()
    showMenu(_("WebNovel Library"), buildLibraryMenuWithActions())
end

local function buildCover(novel, d)
    local Storage = lib("storage")
    local cover_path = novel.cover_path or Storage.getCoverPath(novel.adapter_id, novel.novel_id)
    local cover
    if cover_path and lfs.attributes(cover_path, "mode") == "file" then
        local ok, img = pcall(function()
            return ImageWidget:new{
                file = cover_path,
                width = d.cover_w,
                height = d.cover_h,
                scale_factor = 1,
            }
        end)
        if ok and img then
            cover = FrameContainer:new{
                bordersize = 1, color = _CLR_COVER_BORDER,
                padding = 0,
                dimen = Geom:new{ w = d.cover_w, h = d.cover_h },
                img,
            }
        end
    end
    if not cover then
        local title = novel.title or "?"
        cover = FrameContainer:new{
            bordersize = 1, color = _CLR_COVER_BORDER,
            background = _CLR_COVER_BG,
            padding = 0,
            dimen = Geom:new{ w = d.cover_w, h = d.cover_h },
            CenterContainer:new{
                dimen = Geom:new{ w = d.cover_w, h = d.cover_h },
                TextWidget:new{
                    text = title:sub(1, 2):upper(),
                    face = Font:getFace("smallinfofont", math.max(8, math.floor(d.label_fs * 1.5))),
                },
            },
        }
    end

    local badge = FrameContainer:new{
        bordersize = 0,
        background = Blitbuffer.COLOR_BLACK,
        radius = math.floor(d.badge_sz / 2),
        padding = 0,
        dimen = Geom:new{ w = d.badge_sz, h = d.badge_sz },
        CenterContainer:new{
            dimen = Geom:new{ w = d.badge_sz, h = d.badge_sz },
            TextWidget:new{
                text = tostring(math.min(downloadedCount(novel), 99)),
                face = Font:getFace("cfont", d.badge_fs),
                fgcolor = Blitbuffer.COLOR_WHITE,
                bold = true,
            },
        },
    }
    badge.overlap_offset = {
        d.cover_w - d.badge_sz - math.max(1, math.floor(d.badge_sz / 4)),
        math.max(1, math.floor(d.badge_sz / 3)),
    }

    return OverlapGroup:new{
        dimen = Geom:new{ w = d.cover_w, h = d.cover_h },
        cover,
        badge,
    }
end

function M.build(w, ctx)
    Config.applyLabelToggle(M, _("WebNovel"))
    local scale = Config.getModuleScale("webnovel", ctx.pfx)
    local d = getDims(scale)
    local ok, _Storage, _AdapterLoader, LibraryManager = pcall(function()
        local Storage, AdapterLoader, LM = ensureBackend()
        return Storage, AdapterLoader, LM
    end)
    if not ok or not LibraryManager then
        return CenterContainer:new{
            dimen = Geom:new{ w = w, h = d.empty_h },
            TextWidget:new{
                text = _("WebNovel unavailable"),
                face = Font:getFace("cfont", d.empty_fs),
                fgcolor = CLR_TEXT_SUB,
                width = w - PAD * 2,
            },
        }
    end

    local novels = LibraryManager.getNovelsByStatus("reading")
    if #novels == 0 then
        local empty = InputContainer:new{
            dimen = Geom:new{ w = w, h = d.empty_h },
            CenterContainer:new{
                dimen = Geom:new{ w = w, h = d.empty_h },
                TextWidget:new{
                    text = _("No novels - tap to search"),
                    face = Font:getFace("cfont", d.empty_fs),
                    fgcolor = CLR_TEXT_SUB,
                    width = w - PAD * 2,
                },
            },
        }
        empty.ges_events = {
            TapWebNovelEmpty = { GestureRange:new{ ges = "tap", range = function() return empty.dimen end } },
        }
        function empty:onTapWebNovelEmpty()
            refreshSearchMenu(nil, nil, nil, false)
            return true
        end
        return empty
    end

    local inner_w = w - PAD * 2
    local cols = math.min(#novels, MAX_NOVELS)
    local gap = cols <= 1 and 0 or math.floor((inner_w - MAX_NOVELS * d.cover_w) / (MAX_NOVELS - 1))
    local row = HorizontalGroup:new{ align = "top" }

    for i = 1, cols do
        local novel = novels[i]
        local cover = buildCover(novel, d)
        local label = TextBoxWidget:new{
            text = novel.title or _("Untitled"),
            face = Font:getFace("cfont", d.label_fs),
            fgcolor = CLR_TEXT_SUB,
            width = d.cover_w,
            height = d.line_h * 2,
            alignment = "center",
            height_overflow_show_ellipsis = true,
        }
        local cell_vg = VerticalGroup:new{
            align = "center",
            cover,
            VerticalSpan:new{ width = d.label_gap },
            label,
        }
        local tappable = InputContainer:new{
            dimen = Geom:new{ w = d.cover_w, h = d.cell_h },
            [1] = cell_vg,
            _novel = novel,
        }
        tappable.ges_events = {
            TapWebNovel = { GestureRange:new{ ges = "tap", range = function() return tappable.dimen end } },
            HoldWebNovel = { GestureRange:new{ ges = "hold", range = function() return tappable.dimen end } },
            HoldReleaseWebNovel = { GestureRange:new{ ges = "hold_release", range = function() return tappable.dimen end } },
        }
        function tappable:onTapWebNovel()
            if not openEpub(self._novel) then quickStart(self._novel) end
            return true
        end
        function tappable:onHoldWebNovel() return true end
        function tappable:onHoldReleaseWebNovel()
            showQuickActions(self._novel)
            return true
        end
        row[#row + 1] = FrameContainer:new{
            bordersize = 0,
            padding = 0,
            padding_left = (i > 1) and gap or 0,
            tappable,
        }
    end

    return FrameContainer:new{
        bordersize = 0,
        padding = PAD,
        padding_top = 0,
        padding_bottom = 0,
        row,
    }
end

function M.getHeight(ctx)
    local d = getDims(Config.getModuleScale("webnovel", ctx and ctx.pfx))
    local ok, LibraryManager = pcall(function() return lib("librarymanager") end)
    if ok and LibraryManager and #LibraryManager.getNovelsByStatus("reading") > 0 then
        return Config.getScaledLabelH() + d.cell_h
    end
    return Config.getScaledLabelH() + d.empty_h
end

local function makeScaleItem(ctx_menu)
    local pfx = ctx_menu.pfx
    local _lc = ctx_menu._
    return Config.makeScaleItem({
        text_func = function() return _lc("Scale") end,
        enabled_func = function() return not Config.isScaleLinked() end,
        title = _lc("Scale"),
        info = _lc("Scale for this module.\n100% is the default size."),
        get = function() return Config.getModuleScalePct("webnovel", pfx) end,
        set = function(v) Config.setModuleScale(v, "webnovel", pfx) end,
        refresh = ctx_menu.refresh,
    })
end

function M.getMenuItems(ctx_menu)
    local refresh = ctx_menu.refresh
    local _lc = ctx_menu._
    return {
        makeScaleItem(ctx_menu),
        Config.makeLabelToggleItem("webnovel", _("WebNovel"), refresh, _lc),
        { text = _("Search Novels"), sub_item_table_func = function() return buildSearchMenu() end },
        { text = _("My Library"), sub_item_table_func = function() return buildLibraryMenu() end },
        { text = _("Open from URL"), sub_item_table_func = function() return buildUrlMenu() end },
        { text = _("Manage Adapters"), sub_item_table_func = function() return buildAdapterMenu() end },
        { text = _("Authentication"), sub_item_table_func = function() return buildAuthMenu() end },
    }
end

M.showTab = showWebNovelTab
M.showSearchDialog = showSearchDialog
M.showLibraryMenu = showLibraryMenu
function M.preloadBackend()
    local ok_storage, Storage = pcall(require, "webnovel/lib/storage")
    if ok_storage and Storage then
        pcall(Storage.ensureDataDirs)
        local ok_al, AdapterLoader = pcall(require, "webnovel/lib/adapterloader")
        if ok_al and AdapterLoader then pcall(AdapterLoader.loadAll) end
    end
end

return M
