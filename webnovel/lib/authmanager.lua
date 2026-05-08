-- webnovel/lib/authmanager.lua — SimpleUI WebNovel module
-- Per-adapter session/credential storage.
local Storage = require("webnovel/lib/storage")
local logger = require("logger")

local AuthManager = {
    sessions = nil,
}

function AuthManager.getSessionsPath()
    return Storage.getAuthDir() .. "/sessions.json"
end

function AuthManager.loadSessions()
    local sessions = Storage.readJSON(AuthManager.getSessionsPath())
    if not sessions then
        sessions = {}
        Storage.writeJSON(AuthManager.getSessionsPath(), sessions)
    end
    AuthManager.sessions = sessions
    return sessions
end

function AuthManager.saveSessions()
    if AuthManager.sessions then
        Storage.writeJSON(AuthManager.getSessionsPath(), AuthManager.sessions)
    end
end

function AuthManager.getSession(adapter_id)
    local sessions = AuthManager.sessions or AuthManager.loadSessions()
    local session = sessions[adapter_id]

    if not session then
        return nil
    end

    if session.expires_at then
        local now = os.date("!%Y-%m-%dT%H:%M:%SZ")
        if session.expires_at < now then
            logger.info("AuthManager: Session expired for", adapter_id)
            AuthManager.clearSession(adapter_id)
            return nil
        end
    end

    return session
end

function AuthManager.setSession(adapter_id, session_data)
    local sessions = AuthManager.sessions or AuthManager.loadSessions()

    sessions[adapter_id] = {
        type = session_data.type or "cookie",
        data = session_data.data,
        expires_at = session_data.expires_at,
        username = session_data.username,
        created_at = os.date("!%Y-%m-%dT%H:%M:%SZ"),
    }

    AuthManager.sessions = sessions
    AuthManager.saveSessions()
end

function AuthManager.clearSession(adapter_id)
    local sessions = AuthManager.sessions or AuthManager.loadSessions()
    sessions[adapter_id] = nil
    AuthManager.sessions = sessions
    AuthManager.saveSessions()
end

function AuthManager.isLoggedIn(adapter_id)
    return AuthManager.getSession(adapter_id) ~= nil
end

function AuthManager.getSessionCookies(adapter_id)
    local session = AuthManager.getSession(adapter_id)
    if not session or session.type ~= "cookie" then
        return nil
    end
    return session.data
end

function AuthManager.getSessionToken(adapter_id)
    local session = AuthManager.getSession(adapter_id)
    if not session then
        return nil
    end
    if session.type == "jwt" then
        return session.data.access_token
    end
    return nil
end

function AuthManager.login(adapter, username, password)
    if not adapter.login then
        return false, "Adapter does not support login"
    end

    local result, err = adapter:login(username, password)
    if not result then
        logger.err("AuthManager: Login failed", adapter.id, err)
        return false, err or "Login failed"
    end

    if not result.success then
        logger.err("AuthManager: Login failed", adapter.id, result.error_message)
        return false, result.error_message or "Login failed"
    end

    AuthManager.setSession(adapter.id, {
        type = result.session_type or "cookie",
        data = result.session_data,
        expires_at = result.expires_at,
        username = username,
    })

    return true, nil
end

function AuthManager.logout(adapter_id)
    AuthManager.clearSession(adapter_id)
end

function AuthManager.refreshSession(adapter, session)
    if not adapter.refreshSession then
        return false
    end

    local result = adapter:refreshSession(session.data)
    if result and result.success then
        AuthManager.setSession(adapter.id, {
            type = session.type,
            data = result.session_data,
            expires_at = result.expires_at,
            username = session.username,
        })
        return true
    end

    return false
end

return AuthManager
