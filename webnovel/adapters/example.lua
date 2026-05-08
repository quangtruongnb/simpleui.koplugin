-- webnovel/adapters/example.lua — SimpleUI WebNovel module
local Adapter = {
    id = "example",
    name = "Example Adapter",
    url = "https://example.com",
    language = "en",
    requires_auth = false,
    version = "1.0.0",

    rate_limit = {
        requests_per_minute = 30,
        delay_between_chapters_ms = 2000,
    },
}

function Adapter:search(keyword, page)
    page = page or 1
    return {
        {
            id = "novel-1",
            title = "Example Novel",
            author = "Example Author",
            cover_url = "https://example.com/cover.jpg",
            url = "https://example.com/novel/1",
        },
    }
end

function Adapter:getNovelInfo(url_or_id)
    return {
        id = "novel-1",
        title = "Example Novel",
        author = "Example Author",
        description = "This is an example novel description.",
        cover_url = "https://example.com/cover.jpg",
        status = "ongoing",
        genres = {"Fantasy", "Adventure"},
        chapter_count = 100,
    }
end

function Adapter:getChapterList(novel_id, page)
    local chapters = {}
    for i = 1, 10 do
        table.insert(chapters, {
            id = string.format("%03d", i),
            title = "Chapter " .. i,
            url = "https://example.com/novel/1/chapter/" .. i,
            index = i,
        })
    end
    return chapters
end

function Adapter:getChapterContent(chapter_id)
    return {
        title = "Chapter " .. chapter_id,
        content_html = "<p>This is example chapter content for chapter " .. chapter_id .. ".</p>",
        next_chapter_id = nil,
        prev_chapter_id = nil,
    }
end

return Adapter
