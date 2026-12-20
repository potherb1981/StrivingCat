-- StrivingCat for ClocTeck HoloCubic
-- 320x240 / Lua + LVGL 8.3 / 单前景应用
-- 移植自网页版 wardrobe.html：6 套造型 + 4 个场景 + 专注倒计时 + 合成音效

local APP = { VERSION = "1.2.3" }

local SCREEN_W, SCREEN_H = 320, 240
local TICK_MS = 50
local CAT_S = 1.1
local CAT_W, CAT_H = 110, 92
local GROUND = 196
local FISH_HOME = 34
local APP_DIR = assert(app.current().entry:match("^(.*)/[^/]+$"), "Invalid app entry")
local IMAGE_DIR = APP_DIR:gsub("^/sd/", "S:/") .. "/img"
local locale = dofile(APP_DIR .. "/locale.lua")
local language = locale.language

-- 网页可配置项（须在 beep 之前声明，否则 Lua 会当成全局变量）
local soundEnabled = true
local autoWalkEnabled = true
local speechEnabled = true
local knockEnabled = true
local knockLevel = 1           -- 敲击灵敏度档位：1 灵敏 / 2 标准 / 3 保守
local runningConfig = { scene = 1, look = 1, sound = 1, auto_walk = 1, speech = 1,
                        knock = 1, knock_level = 1, timer_min = 30 }

local root = lv_scr_act()
if lv_obj_clean then pcall(lv_obj_clean, root) end

local function clamp(v, lo, hi)
  if v < lo then return lo end
  if v > hi then return hi end
  return v
end

-- ---------- LVGL 能力探测（兼容不同固件版本） ----------
local fn_fill   = rawget(_G, "lv_canvas_fill_bg") or rawget(_G, "lv_canvas_fill")
local fn_begin  = rawget(_G, "lv_canvas_frame_begin") or rawget(_G, "lv_canvas_begin")
local fn_finish = rawget(_G, "lv_canvas_frame_end") or rawget(_G, "lv_canvas_end")
local fn_rect   = rawget(_G, "lv_canvas_draw_rect")
local fn_line   = rawget(_G, "lv_canvas_draw_line")
local fn_text   = rawget(_G, "lv_canvas_draw_text")
local fn_create = rawget(_G, "lv_canvas_create")
local fn_fontload = rawget(_G, "lv_font_load")
local fn_fontfree = rawget(_G, "lv_font_free")
local fn_imgload = rawget(_G, "lv_img_load_bmp565")   -- 阶段 1 位图背景
local fn_imgdraw = rawget(_G, "lv_canvas_draw_img")
local fn_imgfree = rawget(_G, "lv_img_free_handle")

-- 阶段 1：位图背景总开关。API 缺失 / 资源加载失败 / 运行期贴图失败，
-- 都会自动降级回原来的线条版，保证旧固件和漏传 img/ 时仍能正常跑。
local USE_BITMAP = true
local bmpDiag = false
local bmpHandles = {}        -- number handle，仅供 lv_img_free_handle
local bmpBG = nil             -- 启动时场景 1 的 {handle=N}，仅作加载成功标志
local bmpFirstDrawn = false
local bmpLogBuf = { "StrivingCat bitmap diag start\n" }

local function bmpLog(msg)
  if not bmpDiag then return end
  local line = tostring(msg) .. "\n"
  bmpLogBuf[#bmpLogBuf + 1] = line
  if file and file.append then
    pcall(file.append, APP_DIR .. "/bitmap-log.txt", line)
  elseif file and file.putcontents then
    pcall(file.putcontents, APP_DIR .. "/bitmap-log.txt", table.concat(bmpLogBuf))
  end
end

-- 关键：lv_img_load_bmp565 返回 number handle，但 lv_canvas_draw_img 的 src
-- 必须是 {handle=N} 描述表（官方 espresso.lua:146 / main.lua:83 同款）；
-- 直接把 number 传给 draw_img 会失败并触发 USE_BITMAP 自愈回退。
local function loadBmp(name)
  if not fn_imgload then return nil end
  local ok, h = pcall(fn_imgload, IMAGE_DIR .. "/" .. name)
  if ok and type(h) == "number" and h > 0 then
    bmpHandles[#bmpHandles + 1] = h
    bmpLog("load " .. name .. " ok handle=" .. tostring(h))
    return { handle = h }
  end
  bmpLog("load " .. name .. " FAIL " .. tostring(h))
  return nil
end

-- 阶段 3：4 场景各一张全屏背景，按场景懒加载（共用 loadBmp 的句柄管理）
local BG_FILES = { "bg_walk.bmp", "bg_fish.bmp", "bg_mouse.bmp", "bg_study.bmp" }
local bgCache = {}       -- idx -> {handle=N} 或 false（加载失败）

local function bgSrc(idx)
  if not USE_BITMAP then return nil end
  local s = bgCache[idx]
  if s ~= nil then return s or nil end
  local name = BG_FILES[idx] or BG_FILES[1]
  s = loadBmp(name)
  if not s then
    bgCache[idx] = false
    USE_BITMAP = false
    bmpLog("bg scene=" .. tostring(idx) .. " " .. name .. " unavailable -> lines")
    return nil
  end
  bgCache[idx] = s
  bmpLog("bg scene=" .. tostring(idx) .. " ok " .. name)
  return s
end

local function initBitmap()
  if not USE_BITMAP then return false end
  if not (fn_imgload and fn_imgdraw) then
    USE_BITMAP = false
    bmpLog("api missing load=" .. tostring(fn_imgload ~= nil)
           .. " draw=" .. tostring(fn_imgdraw ~= nil) .. " -> lines")
    return false
  end
  bmpBG = bgSrc(1)
  if not bmpBG then return false end
  bmpLog("init ok bg_handle=" .. tostring(bmpBG.handle)
         .. " free=" .. tostring(fn_imgfree ~= nil))
  return true
end

-- ---------- 阶段 2：精灵资源（懒加载 + cache + 失败自愈） ----------
-- 帧名 {pose}_{dir}{idx}.bmp，例如 walk_l2.bmp；overlay 对称，不分朝向。
local SPRITE_DIR = IMAGE_DIR
local SPRITE_POSES = { idle = 4, walk = 4, sleep = 2, study = 2, jump = 2 }
local USE_SPRITE = true
local spriteCache = {}        -- key -> {handle=N} 或 false（加载失败）
local spriteHandles = {}     -- number handle 列表，供 cleanup 释放
local spriteFails = 0
local spriteFirstLogged = false

local function spriteSrc(key)
  if not USE_SPRITE or not fn_imgload then return nil end
  local s = spriteCache[key]
  if s ~= nil then return s or nil end
  local ok, h = pcall(fn_imgload, SPRITE_DIR .. "/" .. key .. ".bmp")
  if ok and type(h) == "number" and h > 0 then
    s = { handle = h }        -- draw_img 收描述表，free_handle 收 number
    spriteCache[key] = s
    spriteHandles[#spriteHandles + 1] = h
    return s
  end
  spriteCache[key] = false    -- 缓存失败，避免每帧重试
  bmpLog("sprite load FAIL " .. key .. " " .. tostring(h))
  -- 道具缺失只让该道具回退线条版，不连累猫精灵
  if string.sub(key, 1, 5) ~= "prop_" then
    spriteFails = spriteFails + 1
    if spriteFails >= 3 then
      USE_SPRITE = false
      bmpLog("sprites unavailable -> lines")
    end
  end
  return nil
end

local PART_MAIN = rawget(_G, "LV_PART_MAIN") or 0
local ALIGN_LEFT = rawget(_G, "LV_TEXT_ALIGN_LEFT") or 0

if lv_obj_set_style_bg_color then
  pcall(lv_obj_set_style_bg_color, root, 0x050A12, PART_MAIN)
end
if lv_obj_set_style_bg_opa then
  pcall(lv_obj_set_style_bg_opa, root, 255, PART_MAIN)
end
if lv_obj_clear_flag and rawget(_G, "LV_OBJ_FLAG_SCROLLABLE") then
  pcall(lv_obj_clear_flag, root, rawget(_G, "LV_OBJ_FLAG_SCROLLABLE"))
end

local canvas = nil
if fn_create then
  local fmt = rawget(_G, "LV_IMG_CF_TRUE_COLOR") or rawget(_G, "CANVAS_FMT_TRUE_COLOR")
  local ok, c = pcall(function()
    if fmt then return fn_create(root, SCREEN_W, SCREEN_H, fmt) end
    return fn_create(root, SCREEN_W, SCREEN_H)
  end)
  if ok and c then canvas = c end
end
if not canvas then
  if lv_label_create and lv_label_set_text then
    local ok, lab = pcall(lv_label_create, root)
    if ok and lab then pcall(lv_label_set_text, lab, "Canvas unavailable") end
  end
  return
end
if lv_obj_set_pos then pcall(lv_obj_set_pos, canvas, 0, 0) end

-- Noto Sans CJK 字体子集，英文复用含 ASCII 的德文字库。
local font_handles = {}
local zhFont = nil
if fn_fontload then
  local face = language == "en" and "de" or language
  local ok, h = pcall(fn_fontload, APP_DIR .. "/font/cat_" .. face .. ".bin")
  if ok and type(h) == "number" and h > 0 then
    zhFont = h
    font_handles[#font_handles + 1] = h
  end
end
local bigFont = rawget(_G, "LV_FONT_MONTSERRAT_28") or rawget(_G, "LV_FONT_MONTSERRAT_24")
                or rawget(_G, "LV_FONT_MONTSERRAT_20")

local rect_dsc = { bg_color = 0, bg_opa = 255, radius = 0, border_width = 0,
                   border_color = 0, border_opa = 255 }
local line_dsc = { color = 0, opa = 255, width = 1 }
local text_dsc = { color = 0xFFFFFF, opa = 255, font_size = 12,
                   font_handle = nil, align = ALIGN_LEFT }
local rect_mode, line_mode = 0, 0

do
  if fn_rect then
    local ok = pcall(fn_rect, canvas, 0, 0, 1, 1, rect_dsc)
    if ok then
      rect_mode = 1
    else
      local ok2 = pcall(fn_rect, canvas, 0, 0, 1, 1, 0x000000, 255)
      if ok2 then rect_mode = 2 end
    end
  end
  if fn_line then
    local ok = pcall(fn_line, canvas, { 0, 0, 1, 1 }, 2, line_dsc)
    if ok then
      line_mode = 1
    else
      local ok2 = pcall(fn_line, canvas, 0, 0, 1, 1, 0xFFFFFF, 255, 1)
      if ok2 then line_mode = 2 end
    end
  end
end

local function R(x, y, w, h, color, opa, radius, border, bw)
  if not fn_rect or rect_mode == 0 then return end
  x, y, w, h = math.floor(x), math.floor(y), math.floor(w), math.floor(h)
  if w < 1 or h < 1 then return end
  opa = opa or 255
  if rect_mode == 1 then
    rect_dsc.bg_color = color or 0
    rect_dsc.bg_opa = opa
    rect_dsc.radius = radius or 0
    rect_dsc.border_width = bw or 0
    rect_dsc.border_color = border or 0
    rect_dsc.border_opa = opa
    fn_rect(canvas, x, y, w, h, rect_dsc)
  else
    fn_rect(canvas, x, y, w, h, color or 0, opa)
  end
end

local function L(x1, y1, x2, y2, color, width, opa)
  if not fn_line or line_mode == 0 then return end
  x1, y1, x2, y2 = math.floor(x1), math.floor(y1), math.floor(x2), math.floor(y2)
  width, opa = width or 1, opa or 255
  if line_mode == 1 then
    line_dsc.color = color or 0xFFFFFF
    line_dsc.width = width
    line_dsc.opa = opa
    fn_line(canvas, { x1, y1, x2, y2 }, 2, line_dsc)
  else
    fn_line(canvas, x1, y1, x2, y2, color or 0xFFFFFF, opa, width)
  end
end

local function PL(points, color, width, opa)
  local n = #points
  local i = 1
  while i + 3 <= n do
    L(points[i], points[i + 1], points[i + 2], points[i + 3], color, width, opa)
    i = i + 2
  end
end

local function ELL(cx, cy, rx, ry, color, width, opa, steps)
  steps = steps or 16
  local pts = {}
  for i = 0, steps do
    local a = i * 2 * math.pi / steps
    pts[#pts + 1] = cx + rx * math.cos(a)
    pts[#pts + 1] = cy + ry * math.sin(a)
  end
  PL(pts, color, width, opa)
end

local function textWidth(s, size)
  size = size or 12
  local n, i = 0, 1
  while i <= #s do
    local b = s:byte(i)
    if b >= 128 then
      n = n + size
      i = i + (b < 224 and 2 or 3)
    else
      n = n + math.floor(size * 0.62)
      i = i + 1
    end
  end
  return n
end

local function TXT(x, y, maxw, text, color, size, font, align)
  if not fn_text then return end
  text_dsc.color = color or 0xFFFFFF
  text_dsc.opa = 255
  text_dsc.font_size = size or 12
  text_dsc.font_handle = font or (size <= 12 and zhFont or nil)
  text_dsc.align = align or ALIGN_LEFT
  fn_text(canvas, math.floor(x), math.floor(y), math.floor(maxw), tostring(text), text_dsc)
end

if not zhFont then language = "en" end
local tr = locale.translator(language)

-- ---------- 音效：Web Audio 换成 I2S 实时合成 PCM ----------
local audioReady = false
local function ensureAudio()
  if audioReady then return true end
  if not i2s or not i2s.start or not i2s.write then return false end
  local mode = (rawget(i2s, "MODE_MASTER") or 1) + (rawget(i2s, "MODE_TX") or 2)
  local channel = rawget(i2s, "CHANNEL_ONLY_LEFT") or 1
  local format = rawget(i2s, "FORMAT_I2S") or 0
  local ok, err = pcall(i2s.start, 0, {
    mode = mode, rate = 8000, bits = 16, channel = channel,
    format = format, buffer_count = 6, buffer_len = 512, data_out_pin = 48,
  })
  if ok then
    audioReady = true
  else
    audioReady = false
  end
  return audioReady
end

local function releaseAudio()
  if not audioReady then return end
  pcall(i2s.mute, 0)
  pcall(i2s.stop, 0)
  audioReady = false
end

local function beep(freq, dur, gain)
  if not soundEnabled then return end
  local vol = 1
  if sys and sys.getvolume then
    local ok, v = pcall(sys.getvolume)
    if ok and tonumber(v) then vol = clamp(tonumber(v) / 100, 0, 1) end
  end
  local amp = math.floor(9000 * vol * (gain or 1))
  if amp < 60 or not ensureAudio() then return end
  local n = math.floor(8000 * dur)
  local parts = {}
  for i = 0, n - 1 do
    local env = math.min(1, i / 80, (n - i) / 80)
    local s = math.floor(amp * env * math.sin(2 * math.pi * freq * i / 8000))
    if s < 0 then s = s + 65536 end
    parts[#parts + 1] = string.char(s % 256, math.floor(s / 256))
  end
  pcall(i2s.write, 0, table.concat(parts))
end

local SFX = {}
SFX.tap     = function() beep(660, 0.06, 0.8) end
SFX.bug     = function() beep(880, 0.05, 0.8); beep(1180, 0.05, 0.8) end
SFX.chase   = function() beep(420, 0.12, 0.7) end
SFX.escape  = function() beep(700, 0.05, 0.7); beep(1050, 0.08, 0.7) end
SFX.splash  = function() beep(300, 0.10, 0.7) end
SFX.success = function() beep(523, 0.08); beep(659, 0.08); beep(784, 0.10) end
SFX.busy    = function() beep(240, 0.07, 0.7) end
SFX.cheer   = function() beep(523, 0.10); beep(659, 0.10); beep(784, 0.14) end
SFX.ring    = function()
  for _ = 1, 3 do beep(880, 0.12, 0.9); beep(660, 0.12, 0.9) end
  beep(1046, 0.40, 0.9)
end

-- ---------- 状态 ----------
local LOOKS = {
  { name = "原味",   line = "喵～" },
  { name = "艺术家", line = "画一笔！" },
  { name = "酷猫",   line = "酷！" },
  { name = "科学家", line = "让我算算～" },
  { name = "宇航员", line = "目标：星辰大海！" },
  { name = "学生猫", line = "再看五分钟书～" },
}
local SCENES = {
  { name = "散步", hint = "敲一下换装，左右键切换场景" },
  { name = "钓鱼", hint = "单敲追虫，双敲钓鱼" },
  { name = "捉老鼠", hint = "敲一下放出老鼠" },
  { name = "奋斗", hint = "单敲选时长，双敲开始" },
}
local DURS = { 15, 30, 45, 60 }

local T = 0
local sceneIdx, lookIdx = 1, 1
local x, y, dir = 90, GROUND - CAT_H, 1
local targetX, onArrive = nil, nil
local state, stateTicks = "idle", 0
local walkPhase, tailPhase = 0, 0
local blinkAt, blinkLeft = 60, 0
local nextActionAt, sleepUntil = 40, 0
local jumpY, jumpV = 0, 0
local speech, speechUntil = "", 0
local hearts, sparkles = {}, {}
local critter, mouse, fishProp = nil, nil, nil
local pressPending = nil
local timerDurIdx, timerState, timerLeft, timerFlash = 2, "idle", 30 * 60, 0

-- 物理敲击检测（参考 CyberAquarium 的 imu.raw() 加速度判定）
-- 加速度原始值 / 4096 = g；相邻采样差分 delta 抓突变，force 模长排除缓慢倾斜。
-- 与官方不同：官方用「双脉冲」识别「摇一摇」，而我们需要离散的敲一下/敲两下，
-- 双脉冲会要求一次敲击凑齐两次冲击（轻敲凑不齐）且拖长间隔（连击来不及），
-- 因此改为「单脉冲 + 短冷却去抖」：一次冲击即一次敲击，冷却盖住单次敲击的余振。
local KNOCK_LEVELS = {         -- 档位 → {delta阈值(g), force偏离1g阈值}
  { 0.10, 0.06 },             -- 1 灵敏（默认）：轻敲即可
  { 0.16, 0.08 },             -- 2 标准
  { 0.22, 0.12 },             -- 3 保守：防误触
}
local KNOCK_COOLDOWN = 0.22    -- 单次敲击去抖冷却（秒）：必须 < 双击窗口
local DOUBLE_MS = 600
local KNOCK_DIAG = false        -- 写 knock-log.txt 诊断日志；实机调好后可设为 false
local knockLastSeq = nil       -- imu.raw() 采样序号，去重同一帧
local knockLastAccel = nil     -- 上一次加速度 {ax,ay,az}（单位 g）
local knockAt = -1             -- 最近一次确认敲击的时间（秒），做冷却防连发
local knockSamples = 0         -- 收到的新采样总数（诊断用）
local knockDiagAt = -1         -- 上次写心跳日志的时间（秒）

local function syncConfig()
  runningConfig.scene = sceneIdx
  runningConfig.look = lookIdx
  runningConfig.sound = soundEnabled and 1 or 0
  runningConfig.auto_walk = autoWalkEnabled and 1 or 0
  runningConfig.speech = speechEnabled and 1 or 0
  runningConfig.knock = knockEnabled and 1 or 0
  runningConfig.knock_level = knockLevel
  runningConfig.timer_min = DURS[timerDurIdx]
end

local INK   = 0xF3EAD8
local SOFT  = 0xBFD0E4
local PINK  = 0xE89AAA
local GOLD  = 0xE8C15A
local RED   = 0xD95C5C
local BLUE  = 0x7FB3E0
local NIGHT = 0x0B1424

local function setState(s)
  state = s
  stateTicks = 0
end

local function say(text, dur)
  speech = tr(text)
  speechUntil = T + (dur or 40)
end

local function walkTo(tx, cb)
  tx = clamp(tx, 4, SCREEN_W - CAT_W - 4)
  if math.abs(tx - x) < 1.2 then
    if cb then cb() end
    return
  end
  targetX = tx
  onArrive = cb
  setState("walk")
end

local function jump()
  if state == "jump" then return end
  jumpV = -5.2
  setState("jump")
end

local function sparkle(sx, sy)
  for _ = 1, 7 do
    sparkles[#sparkles + 1] = {
      x = sx + (math.random() - 0.5) * 30,
      y = sy + (math.random() - 0.5) * 24,
      life = 16 + math.random(10),
    }
  end
end

local function nextLook()
  lookIdx = lookIdx % #LOOKS + 1
  say(LOOKS[lookIdx].line, 45)
  sparkle(x + CAT_W / 2, y + 10)
  if sceneIdx ~= 4 then jump() end
  SFX.tap()
end

local function startCritter()
  if critter then
    SFX.busy()
    say("等等，我还在追呢！", 30)
    return
  end
  critter = { x = 292, y = 140, phase = 1, t = 0,
              stayX = 172, kind = math.random() < 0.5 and "butterfly" or "dragonfly" }
  SFX.bug()
  say(critter.kind == "butterfly" and "咦？蝴蝶！" or "蜻蜓！等等我！", 35)
end

local function catchFish()
  critter = nil
  targetX, onArrive = nil, nil
  setState("idle")
  fishProp = { t = 0, phase = 1, x = 205 }
  SFX.splash()
  say("咬钩了！收线——", 35)
end

local function throwMouse()
  if mouse then
    SFX.busy()
    say("别急，这只我马上抓到！", 30)
    return
  end
  mouse = { x = 306, y = GROUND - 12, t = 0 }
  SFX.tap()
  say("有老鼠！冲啊——", 40)
end

local function cheer()
  local lines = { "加油，你是最棒的！", "再坚持一下！", "专注！专注！", "奋斗猫绝不认输！" }
  say(lines[math.random(#lines)], 38)
  hearts[#hearts + 1] = { x = x + 40, y = y + 6, life = 24 }
  hearts[#hearts + 1] = { x = x + 68, y = y - 6, life = 20 }
  SFX.cheer()
end

local function nowMs()
  return type(millis) == "function" and millis() or T * TICK_MS
end

local timerTick = 0
local function toggleTimer()
  timerTick = nowMs()
  if timerState == "run" then
    timerState = "pause"
    SFX.tap()
    say("暂停一下", 25)
  elseif timerState == "pause" then
    timerState = "run"
    SFX.tap()
    say("继续专注！", 25)
  else
    timerState = "run"
    timerLeft = DURS[timerDurIdx] * 60
    timerFlash = 0
    SFX.tap()
    say("开始专注！", 30)
  end
end

local function resetTimer()
  timerLeft = DURS[timerDurIdx] * 60
  timerState, timerFlash = "idle", 0
end

local function cycleDuration()
  if sceneIdx ~= 4 or timerState == "run" or timerState == "pause" then return end
  timerDurIdx = timerDurIdx % #DURS + 1
  resetTimer()
  say(string.format(tr("专注 %d 分钟"), DURS[timerDurIdx]), 30)
  SFX.tap()
end

-- 敲一下：按场景分发
--   场景1 散步 → 换装
--   场景2 钓鱼 → 出虫（蝴蝶/蜻蜓随机）
--   场景3 捉鼠 → 放出老鼠
--   场景4 奋斗 → 切换倒计时时长
local function singleAction()
  if sceneIdx == 1 then
    nextLook()
  elseif sceneIdx == 2 then
    startCritter()
  elseif sceneIdx == 3 then
    throwMouse()
  else
    cycleDuration()
  end
end

-- 连敲两下：按场景分发
--   场景2 钓鱼 → 钓小鱼；场景4 奋斗 → 开始/暂停；其他 → 再执行一次敲一下
local function doubleAction()
  if sceneIdx == 4 then
    toggleTimer()
  elseif sceneIdx == 2 then
    -- 追虫途中双击也要能立刻收竿钓鱼（会取消未完成的追虫状态）
    catchFish()
  else
    singleAction()
  end
end

-- 单击/双击判定：窗口内第二次 handlePress 走 doubleAction，超时走 singleAction。
-- 窗口必须大于敲击冷却，否则第二下敲击会被冷却挡在窗口外，连击永远不生效。
local function handlePress()
  local now = nowMs()
  if pressPending then
    local elapsed = (now - pressPending) & 0x7fffffff
    pressPending = nil
    if elapsed <= DOUBLE_MS then
      doubleAction()
      return
    end
    singleAction()
  end
  pressPending = now
end

local function setupScene()
  targetX, onArrive = nil, nil
  critter, mouse, fishProp = nil, nil, nil
  pressPending = nil
  if sceneIdx == 1 then
    x, dir = 90, 1
    y = GROUND - CAT_H
    setState("idle")
    nextActionAt = T + 30
    say("散散步，伸个懒腰～", 40)
  elseif sceneIdx == 2 then
    x, dir = FISH_HOME, 1
    y = GROUND - CAT_H
    setState("idle")
    say("坐岸边钓个鱼吧～", 45)
  elseif sceneIdx == 3 then
    x, dir = 90, 1
    y = GROUND - CAT_H
    setState("idle")
    say("老鼠出没，准备冲！", 40)
  else
    x, dir = 110, 1
    y = GROUND - CAT_H - 8
    setState("study")
    say("专注开始，加油！", 40)
  end
end

local function switchScene(delta)
  if sceneIdx == 4 and timerState == "run" then timerState = "pause" end
  sceneIdx = (sceneIdx - 1 + delta) % #SCENES + 1
  setupScene()
  SFX.tap()
end

-- ---------- 物理敲击检测（单脉冲 + 冷却去抖） ----------
-- 敲一下机身 → 加速度出现一次冲击 → 确认一次敲击 → handlePress 判单击/双击
-- 单击/双击最终走 singleAction/doubleAction，规则与按键完全一致

-- 时间基准：优先 millis()（毫秒，与官方一致），旧固件回退到帧计数推算
local function knockNow()
  if type(millis) == "function" then return millis() / 1000 end
  return T * TICK_MS / 1000
end

-- 诊断日志：实机排查时看 knock-log.txt 就能知道卡在哪一步
local function knockLog(msg)
  if not KNOCK_DIAG then return end
  local line = tostring(msg) .. "\n"
  if file and file.append then
    pcall(file.append, APP_DIR .. "/knock-log.txt", line)
  elseif file and file.putcontents then
    pcall(file.putcontents, APP_DIR .. "/knock-log.txt", line)
  end
end

local function detectKnock()
  if not knockEnabled then return end
  if not (imu and imu.raw) then
    local now = knockNow()
    if now - knockDiagAt >= 5 then
      knockDiagAt = now
      knockLog("imu.raw unavailable")
    end
    return
  end
  local ok, ax, ay, az, _, _, _, _, seq = pcall(imu.raw)
  if not ok or ax == nil or seq == nil then return end
  if seq == knockLastSeq then
    -- 无新采样：每 5 秒写一次心跳，用来判断 IMU 数据源是否活着
    local now = knockNow()
    if now - knockDiagAt >= 5 then
      knockDiagAt = now
      knockLog(string.format("heartbeat samples=%d level=%d lastKnock=%.2f",
                             knockSamples, knockLevel, knockAt))
    end
    return
  end

  knockLastSeq = seq
  knockSamples = knockSamples + 1
  if knockSamples == 1 then knockLog("IMU alive: first sample seq=" .. tostring(seq)) end
  if type(ax) ~= "number" or type(ay) ~= "number" or type(az) ~= "number" then return end

  ax, ay, az = ax / 4096, ay / 4096, az / 4096  -- 转 g
  local last = knockLastAccel
  knockLastAccel = { ax, ay, az }
  if not last then return end                   -- 第一帧无参考值

  local dx, dy, dz = ax - last[1], ay - last[2], az - last[3]
  local delta = math.sqrt(dx * dx + dy * dy + dz * dz)
  local force = math.sqrt(ax * ax + ay * ay + az * az)
  local lv = KNOCK_LEVELS[knockLevel] or KNOCK_LEVELS[1]
  local dTh, fTh = lv[1], lv[2]
  -- 突变 + 力模长偏离 1g，才算一次冲击（排除缓慢倾斜）
  if delta < dTh or math.abs(force - 1) < fTh then return end

  local now = knockNow()
  knockLog(string.format("impulse delta=%.2f force=%.2f th=%.2f/%.2f t=%.2f",
                         delta, force, dTh, fTh, now))
  -- 冷却只挡「单次敲击的余振」，且必须短于双击窗口，否则第二下敲击进不来
  if now - knockAt < KNOCK_COOLDOWN then return end
  knockAt = now
  knockLog("KNOCK confirmed -> handlePress")
  handlePress()                               -- 确认一次敲击，交给单击/双击分发
end

local function setScene(idx)
  idx = clamp(math.floor(idx or 1), 1, #SCENES)
  if idx == sceneIdx then return end
  if sceneIdx == 4 and timerState == "run" then timerState = "pause" end
  sceneIdx = idx
  setupScene()
end

-- ---------- WebUI 控制层 ----------
-- 供 web.lua 调用：校验/应用/状态/操作。
local STATE_NAMES = { idle = "发呆", walk = "散步", sleep = "睡觉",
                      jump = "跳跃", study = "学习", chase = "追赶" }
local TIMER_STATE_NAMES = { idle = "待开始", run = "专注中",
                            pause = "已暂停", done = "已完成" }

local function flag(value, legacy)
  if value == nil then value = legacy end
  return (value == nil or value == true or tonumber(value) == 1) and 1 or 0
end

local function normConfig(src)
  src = type(src) == "table" and src or {}
  return {
    scene     = clamp(math.floor(tonumber(src.scene) or 1), 1, #SCENES),
    look      = clamp(math.floor(tonumber(src.look) or 1), 1, #LOOKS),
    timer_min = (function()
      local m = tonumber(src.timer_min) or 30
      local best, dist = 30, 999
      for _, d in ipairs(DURS) do
        local dd = math.abs(d - m)
        if dd < dist then best, dist = d, dd end
      end
      return best
    end)(),
    sound     = flag(src.sound),
    auto_walk = flag(src.auto_walk),
    speech    = flag(src.speech),
    -- 兼容旧配置：优先 knock，缺失时回退到 tilt，再缺失默认 1
    knock     = flag(src.knock, src.tilt),
    knock_level = clamp(math.floor(tonumber(src.knock_level) or 1), 1, #KNOCK_LEVELS),
  }
end

local function applyDuration(minutes)
  if timerState == "run" or timerState == "pause" then return end
  for i, d in ipairs(DURS) do
    if d == minutes and timerDurIdx ~= i then
      timerDurIdx = i
      resetTimer()
      return
    end
  end
end

local ctl = {}
ctl.defaults = { scene = 1, look = 1, timer_min = 30,
                 sound = 1, auto_walk = 1, speech = 1, knock = 1, knock_level = 1 }

function ctl.saved_config(saved)
  return normConfig(saved)
end

function ctl.valid(config)
  if type(config) ~= "table" then return false end
  local sc = tonumber(config.scene)
  local lk = tonumber(config.look)
  local tm = tonumber(config.timer_min)
  if not sc or sc < 1 or sc > #SCENES then return false end
  if not lk or lk < 1 or lk > #LOOKS then return false end
  if not tm then return false end
  local okDur = false
  for _, d in ipairs(DURS) do if d == tm then okDur = true end end
  if not okDur then return false end
  for _, k in ipairs({ "sound", "auto_walk", "speech" }) do
    local v = tonumber(config[k])
    if v ~= 0 and v ~= 1 then return false end
  end
  if config.knock ~= nil then
    local v = tonumber(config.knock)
    if v ~= 0 and v ~= 1 then return false end
  end
  if config.knock_level ~= nil then
    local v = tonumber(config.knock_level)
    if not v or v < 1 or v > #KNOCK_LEVELS then return false end
  end
  return true
end

function ctl.apply(config)
  local cfg = normConfig(config)
  soundEnabled = cfg.sound == 1
  if not soundEnabled then releaseAudio() end
  autoWalkEnabled = cfg.auto_walk == 1
  speechEnabled = cfg.speech == 1
  knockEnabled = cfg.knock == 1
  knockLevel = cfg.knock_level
  knockLastSeq, knockLastAccel, knockAt = nil, nil, -1
  knockSamples, knockDiagAt = 0, -1
  setScene(cfg.scene)
  lookIdx = cfg.look
  applyDuration(cfg.timer_min)
  syncConfig()
end

function ctl.get_state()
  syncConfig()
  local st = {
    language = language, version = APP.VERSION, config = runningConfig,
    font_loaded = zhFont ~= nil, imu_samples = knockSamples, audio_ready = audioReady,
    scene = sceneIdx, scene_name = tr(SCENES[sceneIdx].name),
    look = lookIdx, look_name = tr(LOOKS[lookIdx].name),
    state = state, state_name = tr(STATE_NAMES[state] or state),
    x = math.floor(x),
    timer_left = math.ceil(timerLeft),
    timer_min = DURS[timerDurIdx],
    timer_state = timerState,
    timer_state_name = tr(TIMER_STATE_NAMES[timerState] or timerState),
    fps = APP.fps,
    render_mode = (USE_BITMAP and USE_SPRITE) and "bitmap+sprite"
                  or (USE_BITMAP and "bitmap") or (USE_SPRITE and "sprite") or "lines",
    bitmap_scene = USE_BITMAP and sceneIdx or 0,   -- 阶段 3：当前生效的位图背景场景
    sprite_pose = USE_SPRITE and state or "",
  }
  return st
end

function ctl.action(name, value)
  if name == "scene" then
    setScene(tonumber(value) or sceneIdx); return true
  elseif name == "look" then
    local idx = clamp(math.floor(tonumber(value) or lookIdx), 1, #LOOKS)
    lookIdx = idx
    say(LOOKS[idx].line, 45)
    sparkle(x + CAT_W / 2, y + 10)
    if sceneIdx ~= 4 then jump() end
    SFX.tap()
    return true
  elseif name == "timer_min" then
    if timerState == "run" or timerState == "pause" then return false, "timer_active" end
    applyDuration(tonumber(value) or DURS[timerDurIdx])
    return true
  elseif name == "interact" then
    singleAction(); return true
  elseif name == "fish" then
    if sceneIdx ~= 2 then setScene(2) end
    catchFish(); return true
  elseif name == "mouse" then
    if sceneIdx ~= 3 then setScene(3) end
    throwMouse(); return true
  elseif name == "cheer" then
    if sceneIdx ~= 4 then setScene(4) end
    cheer(); return true
  elseif name == "jump" then
    jump(); return true
  elseif name == "say" then
    say("喵～网页那边好呀！", 45)
    return true
  elseif name == "timer_start" or name == "timer_pause" then
    if sceneIdx ~= 4 then setScene(4) end
    if name == "timer_pause" or timerState ~= "run" then toggleTimer() end
    return true
  elseif name == "timer_reset" then
    resetTimer()
    return true
  end
  return false, "unknown_action"
end

-- ---------- 更新 ----------
local function updateCritter()
  if not critter then return end
  if critter.phase == 1 then
    critter.t = critter.t + 1
    local p = critter.t / 24
    critter.x = 292 + (critter.stayX - 292) * p
    critter.y = 140 + 10 * p
    if critter.t >= 24 then
      critter.phase = 2
      SFX.chase()
    end
  elseif critter.phase == 2 then
    if not targetX then walkTo(critter.stayX + 12, nil) end
    if math.abs(x - (critter.stayX + 12)) < 7 then
      critter.phase = 3
      critter.t = 0
      SFX.escape()
      jump()
      say("没追上，回岸边继续钓～", 45)
    end
  elseif critter.phase == 3 then
    critter.t = critter.t + 1
    local p = critter.t / 14
    critter.x = critter.stayX + (350 - critter.stayX) * p
    critter.y = 150 - 60 * p
    if critter.t >= 14 then
      critter.phase = 4
      walkTo(FISH_HOME, function()
        critter = nil
        setState("idle")
        say("继续钓鱼～", 30)
      end)
    end
  end
end

local function updateMouse()
  if not mouse then return end
  mouse.t = mouse.t + 1
  mouse.x = mouse.x - 2.4
  if mouse.x <= 16 then
    mouse = nil
    targetX, onArrive = nil, nil
    setState("idle")
    say("跑掉了…下次一定！", 35)
    return
  end
  if state ~= "jump" then
    targetX = clamp(mouse.x - 16, 4, SCREEN_W - CAT_W - 4)
    onArrive = nil
    if state ~= "walk" then setState("walk") end
  end
  if math.abs((x + CAT_W / 2) - mouse.x) < 18 then
    jump()
    sparkle(mouse.x, mouse.y)
    SFX.success()
    say("抓到啦！", 40)
    mouse = nil
    targetX, onArrive = nil, nil
  end
end

local function updateFish()
  if not fishProp then return end
  fishProp.t = fishProp.t + 1
  if fishProp.phase == 1 and fishProp.t >= 16 then
    fishProp.phase = 2
    SFX.success()
    sparkle(fishProp.x, 168)
    say("钓到啦！今晚有鱼吃！", 45)
  end
  if fishProp.phase == 2 and fishProp.t >= 40 then
    fishProp = nil
  end
end

local function update()
  T = T + 1
  stateTicks = stateTicks + 1
  tailPhase = tailPhase + 0.15
  detectKnock()

  if T >= blinkAt then
    blinkLeft = 3
    blinkAt = T + 50 + math.random(70)
  end
  if blinkLeft > 0 then blinkLeft = blinkLeft - 1 end

  if pressPending and ((nowMs() - pressPending) & 0x7fffffff) >= DOUBLE_MS then
    pressPending = nil
    singleAction()
  end

  if targetX then
    local d = targetX - x
    if math.abs(d) < 1.3 then
      x = targetX
      targetX = nil
      local cb = onArrive
      onArrive = nil
      setState("idle")
      if cb then cb() end
    else
      dir = d > 0 and 1 or -1
      x = x + (d > 0 and 1.6 or -1.6)
      walkPhase = walkPhase + 0.42
      if state ~= "walk" then setState("walk") end
    end
  end

  if state == "jump" then
    jumpY = jumpY + jumpV
    jumpV = jumpV + 0.35
    if jumpY >= 0 then
      jumpY = 0
      setState("idle")
    end
  end

  if sceneIdx == 1 then
    if state == "sleep" then
      if T >= sleepUntil then
        setState("idle")
        nextActionAt = T + 30
      end
    elseif autoWalkEnabled and state == "idle" and not targetX and T >= nextActionAt then
      local r = math.random()
      if r < 0.55 then
        walkTo(math.random(10, SCREEN_W - CAT_W - 10), nil)
        nextActionAt = T + 60
      elseif r < 0.80 then
        setState("sleep")
        sleepUntil = T + 70
        say("Zzz…", 70)
      else
        say("喵～", 40)
        nextActionAt = T + 50
      end
    end
  elseif sceneIdx == 2 then
    updateCritter()
    updateFish()
  elseif sceneIdx == 3 then
    updateMouse()
  else
    if state ~= "jump" and state ~= "walk" then setState("study") end
    if timerState == "run" then
      local now = nowMs()
      timerLeft = timerLeft - ((now - timerTick) & 0x7fffffff) / 1000
      timerTick = now
      if timerLeft <= 0 then
        timerLeft = 0
        timerState = "done"
        timerFlash = 60
        SFX.ring()
        sparkle(160, 52)
        say("时间到！辛苦啦", 60)
      end
    end
    if timerFlash > 0 then timerFlash = timerFlash - 1 end
  end

  local i = #hearts
  while i >= 1 do
    hearts[i].life = hearts[i].life - 1
    hearts[i].y = hearts[i].y - 0.7
    if hearts[i].life <= 0 then table.remove(hearts, i) end
    i = i - 1
  end
  i = #sparkles
  while i >= 1 do
    sparkles[i].life = sparkles[i].life - 1
    if sparkles[i].life <= 0 then table.remove(sparkles, i) end
    i = i - 1
  end
end

-- ---------- 绘制 ----------
local function TX(lx)
  if dir == 1 then return x + lx * CAT_S end
  return x + (100 - lx) * CAT_S
end

local function TY(ly)
  local bob = 0
  if sceneIdx == 4 and state == "study" then bob = math.sin(T * 0.18) * 2 end
  return y + ly * CAT_S + jumpY + bob
end

-- 钓鱼竿专用固定坐标：锚在岸边 FISH_HOME，不随 dir 镜像、不随猫走动，
-- 保证竿身永远朝右侧水面一个方向（追虫时由 drawSceneProps 收竿）。
local function FX(lx) return FISH_HOME + lx * CAT_S end
local function FY(ly) return (GROUND - CAT_H) + ly * CAT_S end

local function LPoly(t, color, width, opa)
  local pts = {}
  for i = 1, #t, 2 do
    pts[#pts + 1] = TX(t[i])
    pts[#pts + 1] = TY(t[i + 1])
  end
  PL(pts, color, width, opa)
end

local function LL(x1, y1, x2, y2, color, width, opa)
  L(TX(x1), TY(y1), TX(x2), TY(y2), color, width, opa)
end

local function drawGround()
  if sceneIdx == 2 then
    R(0, GROUND - 6, 154, 22, 0xC2A26A, 255, 4)
    R(154, 168, 166, 40, 0x123A5C, 255)
    for wy = 178, 202, 8 do
      L(160, wy, 312, wy, 0x2C6C98, 1, 150)
    end
    L(154, 168, 320, 168, 0x5FA8D8, 2, 255)
  else
    L(0, GROUND + 2, SCREEN_W, GROUND + 2, 0x2E4A62, 2, 255)
    for gx = 12, 312, 34 do
      L(gx, GROUND + 2, gx - 3, GROUND - 5, 0x2E4A62, 1, 180)
      L(gx, GROUND + 2, gx + 3, GROUND - 5, 0x2E4A62, 1, 180)
    end
    if sceneIdx == 3 then
      R(6, GROUND - 10, 18, 12, 0x2A211C, 255, 6)
      ELL(15, GROUND - 4, 5, 3, 0x000000, 1, 255, 10)
    end
  end
end

local function drawOutfit()
  local lk = lookIdx
  if lk == 2 then
    LPoly({ 30, 16, 38, 6, 60, 6, 70, 16, 50, 20 }, RED, 2, 255)
    L(TX(50), TY(18), TX(50), TY(12), GOLD, 2, 255)
    R(TX(44), TY(40), 6 * CAT_S, 5 * CAT_S, RED, 255)
    R(TX(51), TY(40), 6 * CAT_S, 5 * CAT_S, RED, 255)
  elseif lk == 3 then
    R(TX(35), TY(21), 14 * CAT_S, 10 * CAT_S, 0x101318, 255, 2)
    R(TX(52), TY(21), 14 * CAT_S, 10 * CAT_S, 0x101318, 255, 2)
    L(TX(49), TY(25), TX(52), TY(25), 0x101318, 2, 255)
    ELL(TX(50), TY(48), 19 * CAT_S, 9 * CAT_S, GOLD, 2, 255, 14)
  elseif lk == 4 then
    R(TX(30), TY(40), 40 * CAT_S, 10 * CAT_S, BLUE, 255, 3)
    L(TX(31), TY(45), TX(69), TY(45), 0xE8F2FA, 2, 255)
    LPoly({ 34, 49, 25, 58, 28, 66 }, BLUE, 3, 255)
  elseif lk == 5 then
    ELL(TX(50), TY(26), 25 * CAT_S, 24 * CAT_S, SOFT, 2, 255, 20)
    L(TX(34), TY(16), TX(40), TY(11), 0xFFFFFF, 2, 200)
    R(TX(30), TY(44), 40 * CAT_S, 5 * CAT_S, GOLD, 255, 2)
    R(TX(56), TY(58), 9 * CAT_S, 7 * CAT_S, GOLD, 255, 1)
  elseif lk == 6 then
    LPoly({ 34, 42, 50, 53, 66, 42 }, BLUE, 3, 255)
    R(TX(47), TY(50), 7 * CAT_S, 8 * CAT_S, RED, 255, 1)
    R(TX(33), TY(61), 34 * CAT_S, 15 * CAT_S, 0xEDE3C8, 255, 1)
    L(TX(50), TY(61), TX(50), TY(76), 0x9A8E72, 1, 255)
    L(TX(37), TY(66), TX(46), TY(66), 0x9A8E72, 1, 255)
    L(TX(54), TY(66), TX(63), TY(66), 0x9A8E72, 1, 255)
  end
end

-- 现有动画变量 -> 帧索引：state 选帧组，walkPhase/T 选组内帧，dir 选朝向
local function spriteFrame()
  local pose, idx
  if state == "walk" then
    pose, idx = "walk", math.floor(walkPhase / 1.2) % 4
  elseif state == "sleep" then
    pose, idx = "sleep", math.floor(T / 12) % 2
  elseif state == "study" then
    pose, idx = "study", math.floor(T / 14) % 2
  elseif state == "jump" then
    pose, idx = "jump", 0
  else
    pose, idx = "idle", math.floor(T / 6) % 4
    if blinkLeft > 0 then idx = 2 end    -- idle 第 2 帧为眨眼帧
  end
  if idx >= (SPRITE_POSES[pose] or 4) then idx = 0 end
  return pose .. "_" .. (dir == 1 and "r" or "l") .. idx
end

local function drawCatSprite()
  if not USE_SPRITE or not fn_imgdraw then return false end
  local key = spriteFrame()
  local src = spriteSrc(key)
  if not src then return false end
  local bob = 0
  if sceneIdx == 4 and state == "study" then bob = math.sin(T * 0.18) * 2 end
  local px = math.floor(x + 0.5)
  local py = math.floor(y + jumpY + bob + 0.5)
  local ok, err = pcall(fn_imgdraw, canvas, px, py, src)
  if not ok then
    USE_SPRITE = false
    bmpLog("sprite draw FAIL " .. key .. " err=" .. tostring(err) .. " -> lines")
    return false
  end
  if not spriteFirstLogged then
    spriteFirstLogged = true
    bmpLog("sprite first ok key=" .. key)
  end
  -- 服装 overlay（左右对称，一份资源两向复用）
  if lookIdx >= 2 then
    local o = spriteSrc("outfit_" .. lookIdx)
    if o then pcall(fn_imgdraw, canvas, px, py, o) end
  end
  if sceneIdx == 4 then
    local b = spriteSrc("band")
    if b then pcall(fn_imgdraw, canvas, px, py, b) end
  end
  if state == "sleep" then
    TXT(px + 72, py + 8, 40, "Zzz", SOFT, 12, bigFont)
  end
  return true
end

local function drawCat()
  if drawCatSprite() then return end   -- 精灵版优先，失败自动回退下方线条版
  if sceneIdx == 4 then
    LPoly({ 32, 12, 68, 12 }, RED, 3, 255)
    R(TX(66), TY(9), 5 * CAT_S, 7 * CAT_S, RED, 255)
    LL(68, 13, 80, 18, RED, 2, 255)
    LL(68, 13, 78, 9, RED, 2, 255)
  end

  local step = 0
  if state == "walk" then step = math.sin(walkPhase) * 3 end
  LL(40 + step, 70, 40 + step, 80, INK, 2, 255)
  LL(60 - step, 70, 60 - step, 80, INK, 2, 255)
  L(TX(36 + step), TY(80), TX(45 + step), TY(80), INK, 2, 255)
  L(TX(56 - step), TY(80), TX(65 - step), TY(80), INK, 2, 255)

  local wag = math.sin(tailPhase) * 6
  LPoly({ 74, 62, 84, 58, 92, 50 + wag, 90, 42 + wag }, INK, 2, 255)

  LPoly({ 30, 46, 24, 60, 26, 70, 74, 70, 76, 58, 70, 44 }, INK, 2, 255)
  ELL(TX(50), TY(26), 18 * CAT_S, 16 * CAT_S, INK, 2, 255, 20)
  LPoly({ 36, 14, 32, 2, 46, 10 }, INK, 2, 255)
  LPoly({ 64, 14, 68, 2, 54, 10 }, INK, 2, 255)
  LPoly({ 36, 12, 35, 6, 43, 10 }, PINK, 1, 255)
  LPoly({ 64, 12, 65, 6, 57, 10 }, PINK, 1, 255)

  if blinkLeft > 0 then
    LL(40, 26, 46, 26, INK, 2, 255)
    LL(54, 26, 60, 26, INK, 2, 255)
  else
    R(TX(42), TY(23), 4 * CAT_S, 5 * CAT_S, INK, 255)
    R(TX(56), TY(23), 4 * CAT_S, 5 * CAT_S, INK, 255)
  end
  R(TX(48), TY(31), 5 * CAT_S, 3 * CAT_S, PINK, 255)
  LL(50, 34, 47, 37, INK, 1, 255)
  LL(50, 34, 53, 37, INK, 1, 255)
  LL(38, 33, 22, 30, SOFT, 1, 255)
  LL(38, 36, 22, 38, SOFT, 1, 255)
  LL(62, 33, 78, 30, SOFT, 1, 255)
  LL(62, 36, 78, 38, SOFT, 1, 255)
  R(TX(34), TY(33), 6 * CAT_S, 4 * CAT_S, PINK, 130)
  R(TX(61), TY(33), 6 * CAT_S, 4 * CAT_S, PINK, 130)

  drawOutfit()

  if state == "sleep" then
    TXT(TX(72), TY(10), 40, "Zzz", SOFT, 12, bigFont)
  end
end

-- 阶段 3：动态小道具精灵，与猫共用 spriteSrc 的懒加载/缓存/失败自愈。
-- 贴图失败返回 false，调用方立即落回原来的 canvas 线条绘制。
local propFirstLogged = false
local function drawProp(key, ox, oy)
  if not USE_SPRITE or not fn_imgdraw then return false end
  local src = spriteSrc(key)
  if not src then return false end
  local ok, err = pcall(fn_imgdraw, canvas,
                        math.floor(ox + 0.5), math.floor(oy + 0.5), src)
  if not ok then
    bmpLog("prop draw FAIL " .. key .. " err=" .. tostring(err))
    return false
  end
  if not propFirstLogged then
    propFirstLogged = true
    bmpLog("prop first ok key=" .. key)
  end
  return true
end

local function drawSceneProps(bitmapBg)
  if sceneIdx == 2 then
    -- 鱼竿固定在岸边且始终朝右水面；追虫(phase>=2)时收竿，符合"放下鱼竿去追赶"
    if not critter or critter.phase <= 1 then
      -- 握把 + 卷线轮
      L(FX(64), FY(56), FX(75), FY(47), 0x5A4632, 5, 255)
      ELL(FX(79), FY(45), 3, 3, 0x6B5A48, 1, 255, 10)
      L(FX(79), FY(45), FX(75), FY(49), 0x6B5A48, 1, 255)
      -- 两节竹竿 + 节环
      L(FX(70), FY(52), FX(96), FY(38), 0xB08A58, 4, 255)
      L(FX(96), FY(38), FX(118), FY(26), 0x9A7448, 3, 255)
      R(FX(95), FY(37), 3, 3, 0x6B5A48, 255, 1)
      -- 竿尖导线环
      ELL(FX(118), FY(26), 2.5, 2.5, 0xB8C8D8, 1, 255, 8)
      -- 鱼线：两段轻微下垂，终点对齐背景里烘焙的鱼漂 (205,176)
      L(FX(118), FY(26), 184, 156, 0xB8C8D8, 1, 200)
      L(184, 156, 205, 176, 0xB8C8D8, 1, 200)
    end
    if not bitmapBg then R(202, 172, 7, 7, GOLD, 255, 2) end
    if critter then
      local cx, cy = critter.x, critter.y
      local flap = math.sin(T * 0.5) * 5
      if critter.kind == "butterfly" then
        if not drawProp("prop_butterfly", cx - 15, cy - flap - 12) then
          ELL(cx - 6, cy - flap, 6, 4, PINK, 2, 255, 10)
          ELL(cx + 6, cy - flap, 6, 4, PINK, 2, 255, 10)
          L(cx, cy, cx, cy + 8, INK, 2, 255)
        end
      else
        if not drawProp("prop_dragonfly", cx - 15, cy - 13) then
          ELL(cx, cy, 9, 3, SOFT, 1, 255, 12)
          ELL(cx - 3, cy - 3, 4, 2, BLUE, 1, 255, 10)
          ELL(cx + 3, cy - 3, 4, 2, BLUE, 1, 255, 10)
          L(cx - 9, cy, cx + 9, cy, INK, 1, 255)
        end
      end
    end
    if fishProp then
      local fy = 176 - 30 * math.min(1, fishProp.t / 16)
      if not drawProp("prop_fish", fishProp.x - 12, fy - 10) then
        ELL(fishProp.x, fy, 10, 6, GOLD, 2, 255, 12)
        L(fishProp.x + 10, fy, fishProp.x + 18, fy - 6, GOLD, 2, 255)
        L(fishProp.x + 10, fy, fishProp.x + 18, fy + 6, GOLD, 2, 255)
        R(fishProp.x + 4, fy - 2, 2, 2, 0x1A1A1A, 255)
      end
      if fishProp.phase == 1 then
        -- 涟漪尺寸随帧扩散，保留 canvas 动态椭圆
        ELL(fishProp.x, 178, 14 + fishProp.t, 4 + fishProp.t * 0.2, 0x5FA8D8, 1, 180, 14)
      end
    end
  elseif sceneIdx == 3 then
    if mouse then
      if not drawProp("prop_mouse", mouse.x - 16, mouse.y - 12) then
        ELL(mouse.x, mouse.y, 9, 6, SOFT, 2, 255, 12)
        ELL(mouse.x - 6, mouse.y - 4, 4, 4, SOFT, 1, 255, 10)
        R(mouse.x + 3, mouse.y - 2, 2, 2, 0x1A1A1A, 255)
        L(mouse.x + 9, mouse.y + 2, mouse.x + 18, mouse.y + 6 + math.sin(T * 0.4) * 3, SOFT, 1, 255)
      end
    end
  elseif sceneIdx == 4 then
    -- 课桌/桌腿/台灯/书堆/纸已烘焙进 bg_study，位图版跳过避免重复叠画
    if not bitmapBg then
      R(20, 190, 280, 8, 0x8A6238, 255, 2)
      R(28, 198, 10, 42, 0x6A4A2A, 255)
      R(282, 198, 10, 42, 0x6A4A2A, 255)
      R(255, 142, 6, 48, 0xB8C8D8, 255)
      L(258, 142, 240, 150, GOLD, 2, 255)
      ELL(242, 158, 12, 6, GOLD, 2, 255, 12)
      R(36, 176, 20, 14, RED, 255)
      R(60, 180, 18, 10, BLUE, 255)
      R(84, 184, 16, 6, GOLD, 255)
      R(150, 182, 40, 8, 0xEDE3C8, 255)
    end
    local penX = 156 + math.sin(T * 0.12) * 8
    if not drawProp("prop_pen", penX - 3, 160) then
      L(penX, 178, penX + 4, 170, INK, 2, 255)
    end
  end

  for _, h in ipairs(hearts) do
    R(h.x - 4, h.y - 4, 8, 8, RED, clamp(h.life * 10, 0, 255), 2)
  end
  for _, s in ipairs(sparkles) do
    local o = clamp(s.life * 14, 0, 255)
    L(s.x - 4, s.y, s.x + 4, s.y, GOLD, 1, o)
    L(s.x, s.y - 4, s.x, s.y + 4, GOLD, 1, o)
  end
end

-- bitmapBg=true 时 HUD 底带已烘焙在背景图里，跳过半透明矩形避免叠色
local function drawHUD(bitmapBg)
  if not bitmapBg then R(0, 0, SCREEN_W, 26, 0x101A2C, 240) end
  TXT(8, 7, 164, tr("场景") .. " " .. sceneIdx .. "/4 " .. tr(SCENES[sceneIdx].name), 0xFFFFFF, 12, zhFont)
  TXT(176, 7, 138, tr("造型") .. " " .. tr(LOOKS[lookIdx].name), GOLD, 12, zhFont)

  if not bitmapBg then R(0, 214, SCREEN_W, 26, 0x101A2C, 240) end
  local hint = SCENES[sceneIdx].hint
  if sceneIdx == 4 and (timerState == "run" or timerState == "pause") then
    hint = "双敲暂停或继续，长按上键重置"
  end
  TXT(8, 220, 304, tr(hint), SOFT, 12, zhFont)

  -- 场景4 倒计时框：压成紧凑横条（底边 70），把猫头顶留给说话气泡
  local timerRect = nil
  if sceneIdx == 4 then
    timerRect = { 70, 28, 180, 42 }        -- x, y, w, h
    local ax, ay, aw, ah = timerRect[1], timerRect[2], timerRect[3], timerRect[4]
    R(ax, ay, aw, ah, 0x101A2C, 235, 6, GOLD, 1)
    local mm = math.floor(math.ceil(timerLeft) / 60)
    local ss = math.ceil(timerLeft) % 60
    local label = string.format("%02d:%02d", mm, ss)
    local col = GOLD
    if timerState == "run" then col = 0xFF7A7A end
    TXT(ax + 10, ay + 4, 96, label, col, 22, bigFont)
    TXT(ax + 106, ay + 12, 68, tr(TIMER_STATE_NAMES[timerState]), 0xFFFFFF, 12, zhFont)
    local total = DURS[timerDurIdx] * 60
    local p = clamp(timerLeft / total, 0, 1)
    local barY = ay + ah - 9
    R(ax + 10, barY, aw - 20, 4, 0x2A3A50, 255)
    R(ax + 10, barY, (aw - 20) * p, 4, col, 255)
    if timerFlash > 0 and math.floor(timerFlash / 6) % 2 == 0 then
      R(0, 0, SCREEN_W, SCREEN_H, RED, 45)
    end
  end

  -- 说话气泡最后绘制：内容永远在最上层，并主动避开倒计时框
  if speechEnabled and T < speechUntil and speech ~= "" then
    local w = textWidth(speech, 12) + 18
    w = clamp(w, 40, 300)
    local bx = clamp(x + CAT_W / 2 - w / 2, 4, SCREEN_W - w - 4)
    local by = clamp(y - 26 + jumpY, 30, 176)
    if timerRect then
      local ax, ay, aw, ah = timerRect[1], timerRect[2], timerRect[3], timerRect[4]
      -- 与倒计时框相交/紧贴则下移到框底之下（猫头顶），留 2px 呼吸位
      if bx < ax + aw and bx + w > ax and by < ay + ah + 2 and by + 22 > ay then
        by = ay + ah + 2
      end
      by = clamp(by, 28, 190)
    end
    R(bx, by, w, 22, 0xFFF7E8, 245, 6, 0x2A2A2A, 1)
    TXT(bx + 8, by + 5, w - 16, speech, 0x2A2A2A, 12, zhFont)
  end
end

local function draw()
  local explicit = false
  if fn_begin then
    local ok = pcall(fn_begin, canvas)
    explicit = ok and true or false
  end

  -- 阶段 3：4 场景各有全屏背景（地形已烘焙），贴图成功即跳过清屏与 drawGround
  local bitmapBg = false
  if USE_BITMAP then
    local src = bgSrc(sceneIdx)
    if src then
      local ok, drawErr = pcall(fn_imgdraw, canvas, 0, 0, src)
      bitmapBg = ok
      if not bitmapBg then
        USE_BITMAP = false                   -- 运行期自愈，后续帧不再尝试贴图
        bmpLog("draw_img FAIL scene=" .. sceneIdx .. " -> lines (self-heal) err="
               .. tostring(drawErr))
      elseif not bmpFirstDrawn then
        bmpFirstDrawn = true
        bmpLog("first bitmap frame drawn scene=" .. sceneIdx)
      end
    end
  end
  if not bitmapBg then
    R(0, 0, SCREEN_W, SCREEN_H, NIGHT, 255)
    drawGround()
  end

  drawCat()
  drawSceneProps(bitmapBg)
  drawHUD(bitmapBg)
  if explicit and fn_finish then
    pcall(fn_finish, canvas)
  elseif lv_obj_invalidate then
    pcall(lv_obj_invalidate, canvas)
  end
end

-- ---------- 按键 ----------
local webUI, cleanup
local function exitApp()
  cleanup()
  app.exit()
end

-- HID Pad uses SELECT/View (bit 12) and HOME (bit 15).
-- Ignore a held button on launch or reconnection until it is released.
local previousButtons
local function padExit()
  if not controller or not controller.state then return false end
  local pad = controller.state("ble-main")
  if not pad or pad.connected == false then
    previousButtons = nil
    return false
  end
  local buttons = math.floor(tonumber(pad.buttons) or 0)
  local pressed = buttons & ~(previousButtons or buttons)
  previousButtons = buttons
  return (pressed & (4096 | 32768)) ~= 0
end

local function onKey(code, evt)
  if evt == key.SHORT then
    if code == key.LEFT then
      switchScene(-1)
    elseif code == key.RIGHT then
      switchScene(1)
    elseif code == key.DOWN then
      nextLook()
    elseif code == key.UP then
      handlePress()
    elseif code == key.HOME then
      exitApp()
    end
  elseif evt == key.LONG_START then
    if code == key.UP and sceneIdx == 4 then resetTimer() end
  end
end

if key and key.on then key.on(onKey) end

-- IMU 事件注册：官方应用（CyberAquarium）都会注册 app.on("imu")，用于激活 IMU 事件源。
-- 回调保持轻量，只记录活跃状态；敲击判定在 detectKnock 里通过 imu.raw() 完成。
-- 上一版删掉了这段注册，导致 imu.raw() 的 seq 长期不变、敲击永远不触发。
local imuEventCount = 0
if app and app.on then
  pcall(app.on, "imu", function(_, roll, pitch)
    imuEventCount = imuEventCount + 1
    if imuEventCount == 1 then knockLog("app.on(imu) event alive") end
  end)
end

-- ---------- 生命周期 ----------
local mainTimer = nil
local stopped = false

cleanup = function()
  if stopped then return end
  stopped = true
  if mainTimer then
    pcall(function() mainTimer:stop() end)
    pcall(function() mainTimer:unregister() end)
    mainTimer = nil
  end
  if key and key.off then pcall(key.off) end
  if app and app.on then pcall(app.on, "imu", nil) end
  releaseAudio()
  if webUI then pcall(function() webUI:close() end); webUI = nil end
  for _, h in ipairs(bmpHandles) do
    if fn_imgfree then pcall(fn_imgfree, h) end
  end
  for _, h in ipairs(spriteHandles) do
    if fn_imgfree then pcall(fn_imgfree, h) end
  end
  bmpLog("cleanup freed bg=" .. #bmpHandles .. " sprites=" .. #spriteHandles)
  bmpHandles = {}
  bmpBG = nil
  bgCache = {}
  spriteHandles = {}
  spriteCache = {}
  if lv_obj_clean then pcall(lv_obj_clean, root) end
  for _, h in ipairs(font_handles) do
    if fn_fontfree then pcall(fn_fontfree, h) end
  end
  font_handles = {}
end

local function tick()
  if stopped then return end
  if app and app.exiting then
    local ok, ex = pcall(app.exiting)
    if ok and ex then
      cleanup()
      if app.exit then pcall(app.exit) end
      return
    end
  end
  if padExit() then exitApp(); return end
  update()
  draw()
  local now = nowMs()
  local elapsed = (now - APP.sampleStart) & 0x7fffffff
  APP.frames = APP.frames + 1
  if elapsed >= 1000 then
    APP.fps = math.floor(APP.frames * 1000 / elapsed + 0.5)
    APP.sampleStart, APP.frames = now, 0
  end
end

-- ---------- WebUI 启动（失败不影响本机运行） ----------
do
  local ok, Web = pcall(dofile, APP_DIR .. "/web.lua")
  if ok and type(Web) == "table" and type(Web.new) == "function" then
    local ok2, inst = pcall(Web.new, APP_DIR, ctl)
    if ok2 and inst then
      ctl.apply(inst.config)
      webUI = inst
      local ok3, err = pcall(function() inst:start() end)
      if not ok3 then
        webUI = nil
        pcall(function() inst:close() end)
      end
    end
  end
end

-- 每轮启动重置诊断日志，方便对照本次实机测试
if KNOCK_DIAG and file and file.putcontents then
  pcall(file.putcontents, APP_DIR .. "/knock-log.txt",
        "StrivingCat knock diag start\n")
end
if bmpDiag and file and file.putcontents then
  pcall(file.putcontents, APP_DIR .. "/bitmap-log.txt", bmpLogBuf[1])
end

initBitmap()
setupScene()
draw()

APP.sampleStart, APP.frames = nowMs(), 0
if tmr and tmr.create then
  mainTimer = tmr.create()
  mainTimer:alarm(TICK_MS, tmr.ALARM_AUTO, function()
    local ok, err = pcall(tick)
    if not ok then
      if file and file.putcontents then
        pcall(file.putcontents, APP_DIR .. "/last-error.txt", tostring(err))
      end
      exitApp()
    end
  end)
end

APP.cleanup = cleanup
