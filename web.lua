-- StrivingCat WebUI backend (参考 CyberAquarium/package/web.lua)
-- 职责：httpd 路由、配置双槽位持久化、token + revision 并发保护。
-- 具体的配置校验/应用/状态/操作由 main.lua 传入的 ctl 对象提供。

local Web = {}
Web.__index = Web

local function decode(raw)
  if type(raw) == "string" and #raw <= 4096 then
    local ok, value = pcall(sjson.decode, raw)
    if ok and type(value) == "table" then return value end
  end
end

local function jsonResponse(body, status)
  return {
    status = status or "200 OK",
    type = "application/json; charset=utf-8",
    headers = { ["Cache-Control"] = "no-store" },
    body = sjson.encode(body),
  }
end

function Web.new(directory, ctl)
  local self = setmetatable({
    directory = directory,
    ctl = ctl,
    routes = {},
    slots = {},
    config = ctl.defaults,
    revision = 0,
    base = (app and app.route_base and app.route_base()) or "",
    token = tostring(tmr.now()) .. "-" .. tostring(math.random(0x7fffffff)),
    notice = nil,
  }, Web)

  -- 双槽位：中断写入时上一份配置仍可用
  for slot = 0, 1 do
    local saved = decode(file.getcontents(self:path(slot)))
    if saved and type(saved.config) == "table" then
      local cfg = ctl.saved_config(saved.config)
      local rev = tonumber(saved.revision) or 0
      if cfg and (rev % 2) == slot and rev > self.revision then
        self.revision, self.config = rev, cfg
      end
      self.slots[slot] = cfg
    end
  end
  return self
end

function Web:path(slot)
  return self.directory .. "/settings." .. slot .. ".json"
end

function Web:register(method, suffix, handler)
  local path = self.base .. suffix
  local err = httpd.dynamic(method, path, handler)
  if err then error(tostring(err)) end
  self.routes[#self.routes + 1] = { method, path }
end

function Web:save(cfg)
  local rev = self.revision + 1
  local payload = sjson.encode({ revision = rev, config = cfg })
  if not file.putcontents(self:path(rev % 2), payload) then return false end
  self.revision, self.config = rev, cfg
  self.slots[rev % 2] = cfg
  return true
end

-- 把实时状态 + 配置 + 并发令牌打包给页面
function Web:snapshot()
  local st = self.ctl.get_state()
  st.revision = self.revision
  st.token = self.token
  st.notice = self.notice
  return st
end

function Web:start()
  local indexNone = rawget(httpd, "INDEX_NONE") or 0

  httpd.start({ webroot = self.directory, auto_index = indexNone, max_handlers = 32 })

  self:register(httpd.GET, "/", function()
    local body = file.getcontents(self.directory .. "/control.html")
    if not body then
      return { status = "404 Not Found", type = "text/plain; charset=utf-8",
               body = "control.html missing" }
    end
    return { status = "200 OK", type = "text/html; charset=utf-8",
             headers = { ["Cache-Control"] = "no-store" }, body = body }
  end)

  self:register(httpd.GET, "/state", function()
    return jsonResponse(self:snapshot())
  end)

  self:register(httpd.POST, "/settings", function(req)
    local doc = decode(req.getbody())
    if not doc or type(doc.config) ~= "table" then
      return jsonResponse({ error = "invalid" }, "400 Bad Request")
    end
    if doc.token ~= self.token then
      return jsonResponse({ error = "expired" }, "403 Forbidden")
    end
    if doc.revision ~= self.revision then
      return jsonResponse({ error = "conflict", revision = self.revision }, "409 Conflict")
    end
    if not self.ctl.valid(doc.config) then
      return jsonResponse({ error = "invalid_config" }, "400 Bad Request")
    end
    local cfg = self.ctl.saved_config(doc.config)
    if not self:save(cfg) then
      return jsonResponse({ error = "storage" }, "500 Internal Server Error")
    end
    self.ctl.apply(cfg)
    self.notice = nil
    return jsonResponse(self:snapshot())
  end)

  self:register(httpd.POST, "/action", function(req)
    local doc = decode(req.getbody())
    if not doc or type(doc.action) ~= "string" then
      return jsonResponse({ error = "invalid" }, "400 Bad Request")
    end
    if doc.token ~= self.token then
      return jsonResponse({ error = "expired" }, "403 Forbidden")
    end
    local ok, err = self.ctl.action(doc.action, doc.value)
    if not ok then
      return jsonResponse({ error = err or "action_failed" }, "400 Bad Request")
    end
    return jsonResponse(self:snapshot())
  end)
end

function Web:close()
  for _, route in ipairs(self.routes) do
    pcall(httpd.unregister, route[1], route[2])
  end
  self.routes = {}
  pcall(httpd.stop)
end

return Web
