--- === PresenceWebhook ===
---
--- Sends a webhook when you become active after being idle.

local obj = {}

obj.__index = obj

-- Metadata
obj.name = "PresenceWebhook"
obj.version = "0.1"
obj.author = "Manuel Grondona"
obj.license = "MIT"
obj.homepage = ""

obj.config = {
    idleThresholdSeconds = 600,
    cooldownSeconds = 600,
    webhookURL = nil,
    headers = {},
    payloadFn = nil,
    messageTemplate = nil,
    payloadTemplate = nil,
    logPath = hs.configdir .. "/presence-webhook.log",
}

obj.enabled = false
obj.lastActiveAt = hs.timer.secondsSinceEpoch()
obj.lastSentAt = 0

obj.eventTap = nil
obj.menuBar = nil
obj.logHandle = nil

local function now()
    return hs.timer.secondsSinceEpoch()
end

local function iso8601(timestamp)
    return os.date("!%Y-%m-%dT%H:%M:%SZ", math.floor(timestamp))
end

local function renderTemplate(template, values)
    if type(template) ~= "string" then
        return template
    end
    return (template:gsub("{{(.-)}}", function(key)
        key = key:match("^%s*(.-)%s*$")
        local value = values[key]
        if value == nil then
            return ""
        end
        return tostring(value)
    end))
end

local function renderTemplateTable(templateTable, values)
    if type(templateTable) ~= "table" then
        return templateTable
    end

    local rendered = {}
    for key, value in pairs(templateTable) do
        if type(value) == "table" then
            rendered[key] = renderTemplateTable(value, values)
        else
            rendered[key] = renderTemplate(value, values)
        end
    end
    return rendered
end

function obj:_openLog()
    if not self.logHandle then
        self.logHandle = io.open(self.config.logPath, "a")
    end
    return self.logHandle
end

function obj:_closeLog()
    if self.logHandle then
        self.logHandle:close()
        self.logHandle = nil
    end
end

function obj:_log(message)
    local handle = self:_openLog()
    if not handle then
        return
    end
    handle:write(string.format("%s %s\n", iso8601(now()), message))
    handle:flush()
end

function obj:_updateMenu()
    if not self.menuBar then
        return
    end
    if self.enabled then
        self.menuBar:setTitle("Presence 🟢")
    else
        self.menuBar:setTitle("Presence 🔴")
    end
end

function obj:_notify(message)
    hs.notify.new({title = "PresenceWebhook", informativeText = message}):send()
    hs.alert.show(message, 1)
end

function obj:_buildPayload(idleSeconds)
    local baseEvent = {
        event = "user_active_after_idle",
        idle_seconds = idleSeconds,
        timestamp = iso8601(now()),
        host = hs.host.localizedName(),
    }

    if type(self.config.payloadFn) == "function" then
        return self.config.payloadFn(baseEvent)
    end

    local payload = baseEvent

    if type(self.config.messageTemplate) == "string" then
        payload.message = renderTemplate(self.config.messageTemplate, baseEvent)
    end

    if type(self.config.payloadTemplate) == "table" then
        local rendered = renderTemplateTable(self.config.payloadTemplate, baseEvent)
        for key, value in pairs(rendered) do
            payload[key] = value
        end
    end

    return payload
end

function obj:_sendWebhook(idleSeconds)
    if not self.config.webhookURL or self.config.webhookURL == "" then
        self:_log("Webhook URL not configured; skipping")
        return
    end

    local payload = self:_buildPayload(idleSeconds)
    local body = hs.json.encode(payload)
    local headers = {
        ["Content-Type"] = "application/json",
    }

    for key, value in pairs(self.config.headers or {}) do
        headers[key] = value
    end

    hs.http.asyncPost(self.config.webhookURL, body, headers, function(status)
        if status >= 200 and status < 300 then
            self:_log(string.format("Webhook sent (status=%d, idle=%ds)", status, idleSeconds))
        else
            self:_log(string.format("Webhook failed (status=%d, idle=%ds)", status, idleSeconds))
        end
    end)
end

function obj:_handleActivity()
    local current = now()
    local idleSeconds = current - self.lastActiveAt

    if idleSeconds >= self.config.idleThresholdSeconds then
        local sinceLastSend = current - self.lastSentAt
        if sinceLastSend >= self.config.cooldownSeconds then
            self.lastSentAt = current
            self:_sendWebhook(math.floor(idleSeconds))
        else
            self:_log("Cooldown active; skipping webhook")
        end
    end

    self.lastActiveAt = current
end

function obj:_buildMenu()
    if self.menuBar then
        return
    end

    self.menuBar = hs.menubar.new()
    self:_updateMenu()

    self.menuBar:setMenu(function()
        return {
            {
                title = self.enabled and "Disable" or "Enable",
                fn = function()
                    self:toggle()
                end,
            },
            {
                title = "Open Event Log",
                fn = function()
                    hs.execute(string.format("open '%s'", self.config.logPath))
                end,
            },
            {
                title = "Open Permissions",
                fn = function()
                    hs.execute("open 'x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility'")
                end,
            },
            {
                title = "Quit",
                fn = function()
                    self:stop()
                    if self.menuBar then
                        self.menuBar:delete()
                        self.menuBar = nil
                    end
                    self:_notify("Disabled")
                end,
            },
        }
    end)
end

--- PresenceWebhook:init()
--- Method
--- Initializes the Spoon (does not start listeners).
---
--- Parameters:
---  * None
---
--- Returns:
---  * The PresenceWebhook object
function obj:init()
    self:_log("PresenceWebhook initialized")
    return self
end

--- PresenceWebhook:configure(config)
--- Method
--- Applies configuration overrides.
---
--- Parameters:
---  * config - table of configuration overrides
---
--- Returns:
---  * The PresenceWebhook object
function obj:configure(config)
    for key, value in pairs(config or {}) do
        self.config[key] = value
    end
    return self
end

--- PresenceWebhook:start()
--- Method
--- Starts the listener and menu bar.
---
--- Parameters:
---  * None
---
--- Returns:
---  * The PresenceWebhook object
function obj:start()
    if self.enabled then
        return self
    end

    self:_buildMenu()

    self.eventTap = hs.eventtap.new(
        {
            hs.eventtap.event.types.keyDown,
            hs.eventtap.event.types.leftMouseDown,
            hs.eventtap.event.types.rightMouseDown,
            hs.eventtap.event.types.otherMouseDown,
            hs.eventtap.event.types.mouseMoved,
            hs.eventtap.event.types.scrollWheel,
        },
        function()
            if self.enabled then
                self:_handleActivity()
            end
            return false
        end
    )

    self.eventTap:start()
    self.enabled = true
    self:_updateMenu()
    self:_notify("Enabled")
    self:_log("PresenceWebhook enabled")

    return self
end

--- PresenceWebhook:stop()
--- Method
--- Stops the listener.
---
--- Parameters:
---  * None
---
--- Returns:
---  * The PresenceWebhook object
function obj:stop()
    if not self.enabled then
        return self
    end

    if self.eventTap then
        self.eventTap:stop()
        self.eventTap = nil
    end

    self.enabled = false
    self:_updateMenu()
    self:_log("PresenceWebhook disabled")
    self:_closeLog()

    return self
end

--- PresenceWebhook:toggle()
--- Method
--- Toggles the listener on or off.
---
--- Parameters:
---  * None
---
--- Returns:
---  * The PresenceWebhook object
function obj:toggle()
    if self.enabled then
        self:stop()
        self:_notify("Disabled")
    else
        self:start()
    end
    return self
end

return obj
