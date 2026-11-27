-- moon.screens — the built-in screens of moon.app: title, pause, settings, controls, save slots,
-- game over / victory, credits, loading and a yes/no dialog. Each is an app scene definition; a
-- game replaces one by shipping scenes/<name>.lua (or ui/<name>.lua), or restyles all of them
-- through moon.ui.theme (ui/theme.lua returns overrides) and moon.screens.style.
--
--   moon.app.push("confirm", { text = "Quit?", yes = function() moon.sys.quit() end })
--   moon.app.go("gameover", { title = "You fell", lines = { "Score 120" } })
--
-- Labels come from moon.locale ("ui.start", "ui.settings"...) when the game defines them, else from
-- the built-in English/Chinese texts below (conf.lang or the language setting picks one).

local M = {}

M.style = {
  dim = 0x0b0d18b0,          -- behind modal screens
  title_color = 0xffcd75ff,
  title_size = nil,          -- default: 2.5x the theme size
  width = 0.42,              -- menu panel width (fraction of the screen)
}

M.texts = {
  en = {
    start = "Start", continue = "Continue", settings = "Settings", quit = "Quit", resume = "Resume",
    save = "Save game", load = "Load game", title = "Title screen", back = "Back", paused = "Paused",
    volume_master = "Volume", volume_music = "Music", volume_sfx = "Sound", fullscreen = "Fullscreen",
    language = "Language", shake = "Screen shake", flash = "Flashes", controls = "Controls",
    reset = "Reset to defaults", press_key = "Press a key or button (Esc cancels)", keyboard = "Keyboard",
    gamepad = "Gamepad", empty = "Empty", slot = "Slot", autosave = "Autosave", retry = "Retry",
    game_over = "Game over", victory = "Victory", credits = "Credits", loading = "Loading",
    yes = "Yes", no = "No", saved = "Saved", loaded = "Loaded", save_failed = "Save failed",
    mods = "Mods", restart_note = "Changes apply when the game restarts.",
    quit_confirm = "Return to the title screen? Unsaved progress is lost.",
    ["action.left"] = "Left", ["action.right"] = "Right", ["action.up"] = "Up", ["action.down"] = "Down",
    ["action.confirm"] = "Confirm", ["action.cancel"] = "Cancel", ["action.pause"] = "Pause",
  },
  zh = {
    start = "开始游戏", continue = "继续游戏", settings = "设置", quit = "退出", resume = "继续",
    save = "保存进度", load = "读取进度", title = "回到标题", back = "返回", paused = "暂停",
    volume_master = "总音量", volume_music = "音乐", volume_sfx = "音效", fullscreen = "全屏",
    language = "语言", shake = "画面震动", flash = "闪光效果", controls = "按键设置",
    reset = "恢复默认", press_key = "请按下新的按键（Esc 取消）", keyboard = "键盘",
    gamepad = "手柄", empty = "空", slot = "存档", autosave = "自动存档", retry = "再来一次",
    game_over = "游戏结束", victory = "胜利", credits = "制作人员", loading = "加载中",
    yes = "确定", no = "取消", saved = "已保存", loaded = "已读取", save_failed = "保存失败",
    mods = "模组", restart_note = "重启游戏后生效。",
    quit_confirm = "回到标题画面？未保存的进度会丢失。",
    ["action.left"] = "左", ["action.right"] = "右", ["action.up"] = "上", ["action.down"] = "下",
    ["action.confirm"] = "确认", ["action.cancel"] = "取消", ["action.pause"] = "暂停",
  },
}

---Label for a built-in text key (moon.locale "ui.<key>" wins when the game defines it).
function M.t(key)
  local loc = package.loaded["moon.locale"]
  if loc and loc.has("ui." .. key) then return loc.t("ui." .. key) end
  local lang = moon.prefs.get("lang") or (moon.app and moon.app.conf.lang) or "en"
  local texts = M.texts[lang] or M.texts[(lang or ""):sub(1, 2)] or M.texts.en
  return texts[key] or M.texts.en[key] or key
end
local t = M.t

local g = moon.gfx
local ui = moon.ui

local function theme_size() return ui.theme.size or select(2, g.text_size("Ag")) end

-- Shrink the widget padding (for this screen's draw) until `rows` rows fit in `avail` pixels.
local function fit(rows, avail, fn)
  local th = ui.theme
  local saved_pad, saved_sp = th.padding, th.spacing
  local _, lh = g.text_size("Ag", th.font, th.size)
  while th.padding > 1 and rows * (lh + th.padding * 2 + th.spacing) + th.padding * 4 > avail do
    th.padding = th.padding - 1
    th.spacing = math.max(1, th.spacing - 1)
  end
  local ok, err = pcall(fn)
  th.padding, th.spacing = saved_pad, saved_sp
  if not ok then error(err, 0) end
end

local function dim()
  local w, h = g.dimensions()
  g.set_color(M.style.dim)
  g.rect("fill", 0, 0, w, h)
  g.set_color("white")
end

local function panel_x(w)
  local sw = g.dimensions()
  return math.floor((sw - w) / 2)
end

local function heading(text, y, size)
  local sw = g.dimensions()
  g.set_color(M.style.title_color)
  g.print(text, 0, y, { width = sw, align = "center", size = size, outline = 0x0b0d18ff })
  g.set_color("white")
end

-- a centered menu of { label, fn } items under an optional heading; focus starts on the first
local function menu(self, items, opts)
  opts = opts or {}
  local sw, sh = g.dimensions()
  local w = math.floor(sw * (opts.width or M.style.width))
  local labels = {}
  for i, it in ipairs(items) do labels[i] = it[1] end
  local _, lh = g.text_size("Ag")
  local est_h = #items * (lh + ui.theme.padding * 2 + ui.theme.spacing) + ui.theme.padding * 4
  local y = opts.y or math.floor((sh - est_h) / 2 + (opts.offset or 0))
  ui.begin()
  ui.panel(panel_x(w), y, w, nil, { id = (self._name or "menu") .. ":panel" })
  local picked = ui.menu(labels, { id = self._name or "menu" })
  ui.end_panel()
  if not self._focused then
    ui.focus((self._name or "menu") .. ":1")
    self._focused = true
  end
  ui.finish()
  if picked then items[picked][2]() end
  return y
end

local function back_pressed()
  return ui.back() or moon.input.pressed("pause") or moon.input.pressed("cancel")
end

-- ------------------------------------------------------------------ title

M.title = {
  ui = function(self)
    local app = moon.app
    local conf = app.conf
    local sw, sh = g.dimensions()
    if conf.title_image and moon.assets.has(conf.title_image, "image") then
      local img = moon.assets.image(conf.title_image)
      local iw, ih = img:size()
      local s = math.max(sw / iw, sh / ih)
      g.draw(img, sw / 2, sh / 2, 0, s, s, iw / 2, ih / 2)
    end
    local big = M.style.title_size or math.floor(theme_size() * 2.5)
    local ty = math.floor(sh * 0.14)
    heading(conf.title or "moon2d", ty, big)
    local below = ty + big + 8
    if conf.subtitle then
      g.set_color(0xc0c8d8ff)
      g.print(conf.subtitle, 0, below, { width = sw, align = "center" })
      g.set_color("white")
      below = below + theme_size() + 6
    end
    local items = { { t("start"), function() app.new_game() end } }
    if app.can_continue() then table.insert(items, 1, { t("continue"), function() app.continue_game() end }) end
    -- conf.menu = { { text = "Co-op", text_key = "menu.coop", scene = "coop", args = {...} }, ... }
    for _, m in ipairs(conf.menu or {}) do
      local label = (m.text_key and moon.locale.t(m.text_key)) or m.text or m.scene
      items[#items + 1] = { label, function() app.go(m.scene, m.args) end }
    end
    items[#items + 1] = { t("settings"), function() app.push("settings") end }
    if not moon.web then items[#items + 1] = { t("quit"), function() moon.sys.quit() end } end
    menu(self, items, { y = math.max(below + 6, math.floor(sh * 0.45)) })
  end,
}

-- ------------------------------------------------------------------ pause

M.pause = {
  modal = true,
  update = function(self)
    if self._age and self._age > 1 and back_pressed() then
      moon.app.back()
    end
    self._age = (self._age or 0) + 1
  end,
  ui = function(self)
    local app = moon.app
    dim()
    local sw, sh = g.dimensions()
    local hs = math.floor(theme_size() * 1.8)
    local hy = math.floor(sh * 0.08)
    heading(t("paused"), hy, hs)
    local items = { { t("resume"), function() app.back() end } }
    if app.saves_enabled() then
      items[#items + 1] = { t("save"), function() app.push("slots", { mode = "save" }) end }
      items[#items + 1] = { t("load"), function() app.push("slots", { mode = "load" }) end }
    end
    items[#items + 1] = { t("settings"), function() app.push("settings") end }
    items[#items + 1] = { t("title"), function()
      app.push("confirm", { text = t("quit_confirm"), yes = function() app.go_title() end })
    end }
    local top = hy + hs + 6
    fit(#items, sh - top - 4, function() menu(self, items, { y = top }) end)
  end,
}

-- ------------------------------------------------------------------ settings

local function pct(v) return math.floor(v * 100 + 0.5) .. "%" end

M.settings = {
  modal = true,
  update = function(self)
    if self._age and self._age > 1 and ui.back() then moon.app.back() end
    self._age = (self._age or 0) + 1
  end,
  ui = function(self)
    local app = moon.app
    dim()
    local sw, sh = g.dimensions()
    local w = math.floor(sw * 0.86)
    local top = math.floor(sh * 0.06)
    fit(7, sh - top - 4, function()
      ui.begin()
      ui.panel(panel_x(w), top, w, nil, { id = "settings:panel", title = t("settings") })
      local widgets = {}
      for _, bus in ipairs({ "master", "music", "sfx" }) do
        widgets[#widgets + 1] = function()
          local v = moon.audio.volume(bus)
          local nv = ui.slider(t("volume_" .. bus), v, 0, 1, { id = "vol:" .. bus, step = 0.05, format = pct })
          if nv ~= v then app.set_volume(bus, nv) end
        end
      end
      if not moon.web then
        widgets[#widgets + 1] = function()
          local fs = moon.sys.is_fullscreen()
          local nfs = ui.checkbox(t("fullscreen"), fs, { id = "fullscreen" })
          if nfs ~= fs then app.set_fullscreen(nfs) end
        end
      end
      local langs = app.languages()
      if #langs > 1 then
        widgets[#widgets + 1] = function()
          local cur = moon.prefs.get("lang") or app.conf.lang or langs[1]
          local idx = 1
          for i, l in ipairs(langs) do if l == cur then idx = i end end
          local names = {}
          for i, l in ipairs(langs) do names[i] = app.language_name(l) end
          local ni = ui.select(t("language"), names, idx, { id = "lang" })
          if ni ~= idx then app.set_language(langs[ni]) end
        end
      end
      widgets[#widgets + 1] = function()
        local shake = moon.prefs.get("access.shake", 1)
        local ns = ui.slider(t("shake"), shake, 0, 1, { id = "shake", step = 0.25, format = pct })
        if ns ~= shake then moon.prefs.set("access.shake", ns) end
      end
      widgets[#widgets + 1] = function()
        local flash = moon.prefs.get("access.flash", 1)
        local nf = ui.slider(t("flash"), flash, 0, 1, { id = "flash", step = 0.25, format = pct })
        if nf ~= flash then moon.prefs.set("access.flash", nf) end
      end
      widgets[#widgets + 1] = function()
        if ui.button(t("controls"), { id = "controls" }) then app.push("controls") end
      end
      if #moon.mods > 0 then
        widgets[#widgets + 1] = function()
          if ui.button(t("mods"), { id = "mods" }) then app.push("mods") end
        end
      end
      for i = 1, #widgets, 2 do
        ui.row(widgets[i + 1] and 2 or 1)
        widgets[i]()
        if widgets[i + 1] then widgets[i + 1]() end
      end
      if ui.button(t("back"), { id = "back" }) then app.back() end
      ui.end_panel()
      if not self._focused then
        ui.focus("vol:master")
        self._focused = true
      end
      ui.finish()
    end)
  end,
}

-- ------------------------------------------------------------------ controls (rebinding)

M.controls = {
  modal = true,
  update = function(self)
    local ctl = moon.controls
    if self.waiting then
      if self.wait_ticks > 0 then
        self.wait_ticks = self.wait_ticks - 1
        if self.wait_ticks == 0 then moon.input.listen(true) end
        return
      end
      local src = moon.input.listen()
      if src then
        if src == "key:escape" then
          self.waiting = nil
        else
          ctl.rebind(self.waiting, src)
          self.waiting = nil
        end
        moon.app.swallow_input()
      end
      return
    end
    if self._age and self._age > 1 and ui.back() then moon.app.back() end
    self._age = (self._age or 0) + 1
  end,
  ui = function(self)
    local ctl = moon.controls
    dim()
    local sw, sh = g.dimensions()
    local w = math.floor(sw * 0.92)
    local top = math.floor(sh * 0.04)
    local rows = math.ceil(#ctl.order / 2) + 2
    fit(rows, sh - top - 4, function()
      ui.begin()
      ui.panel(panel_x(w), top, w, nil, { id = "controls:panel", title = t("controls") })
      if self.waiting then
        ui.label(t("press_key"))
        ui.label("> " .. moon.app.action_label(self.waiting))
      else
        for i = 1, #ctl.order, 2 do
          ui.row(ctl.order[i + 1] and 2 or 1)
          for j = i, math.min(i + 1, #ctl.order) do
            local action = ctl.order[j]
            -- the main binding of each device (rebinding replaces it)
            local kb = ctl.labels(action, "keyboard")[1] or "-"
            local pad = ctl.labels(action, "gamepad")[1] or "-"
            local label = ("%s  %s  %s"):format(moon.app.action_label(action), kb, pad)
            if ui.button(label, { id = "bind:" .. action, align = "left" }) then
              self.waiting = action
              self.wait_ticks = 2
            end
          end
        end
        ui.row(2)
        if ui.button(t("reset"), { id = "reset" }) then ctl.reset() end
        if ui.button(t("back"), { id = "back" }) then moon.app.back() end
      end
      ui.end_panel()
      if not self._focused and ctl.order[1] then
        ui.focus("bind:" .. ctl.order[1])
        self._focused = true
      end
      ui.finish()
    end)
  end,
}

-- ------------------------------------------------------------------ mods

M.mods = {
  modal = true,
  update = function(self)
    if self._age and self._age > 1 and ui.back() then moon.app.back() end
    self._age = (self._age or 0) + 1
  end,
  ui = function(self)
    dim()
    local sw, sh = g.dimensions()
    local w = math.floor(sw * 0.7)
    ui.begin()
    ui.panel(panel_x(w), math.floor(sh * 0.1), w, nil, { id = "mods:panel", title = t("mods") })
    for _, m in ipairs(moon.mods) do
      local on = moon.prefs.get("mods." .. m.id)
      if on == nil then on = m.active end
      local label = m.name .. (m.version and ("  " .. m.version) or "")
      local nv = ui.checkbox(label, on, { id = "mod:" .. m.id })
      if nv ~= on then moon.prefs.set("mods." .. m.id, nv) end
    end
    ui.label(t("restart_note"), { color = ui.theme.dim })
    if ui.button(t("back"), { id = "back" }) then moon.app.back() end
    ui.end_panel()
    ui.finish()
  end,
}

-- ------------------------------------------------------------------ save slots

local function slot_label(name)
  local meta, time = moon.save.peek(name)
  local label = name == "autosave" and t("autosave") or (t("slot") .. " " .. name:gsub("^slot", ""))
  if not meta then return label .. ":  " .. t("empty") end
  local when = time and os.date("%Y-%m-%d %H:%M", time) or ""
  local where = meta.scene_title or meta.scene or ""
  return ("%s:  %s  %s"):format(label, where, when)
end

M.slots = {
  modal = true,
  update = function(self)
    if self._age and self._age > 1 and ui.back() then moon.app.back() end
    self._age = (self._age or 0) + 1
  end,
  ui = function(self)
    local app = moon.app
    dim()
    local sw, sh = g.dimensions()
    local w = math.floor(sw * 0.75)
    local mode = self.args and self.args.mode or "load"
    ui.begin()
    ui.panel(panel_x(w), math.floor(sh * 0.15), w, nil, { id = "slots:panel", title = t(mode) })
    local names = app.slot_names(mode)
    for _, name in ipairs(names) do
      local exists = moon.save.exists(name)
      if ui.button(slot_label(name), { id = "slot:" .. name, align = "left" }) then
        if mode == "save" then
          local ok = app.save_game(name)
          moon.hud.toast(ok and t("saved") or t("save_failed"))
          app.back()
        elseif exists then
          app.load_game(name)
        end
      end
    end
    if ui.button(t("back"), { id = "back" }) then app.back() end
    ui.end_panel()
    if not self._focused and names[1] then
      ui.focus("slot:" .. names[1])
      self._focused = true
    end
    ui.finish()
  end,
}

-- ------------------------------------------------------------------ game over / victory

local function result_screen(default_title)
  return {
    load = function(self)
      self.t = 0
      local a = self.args or {}
      self.heading = a.title or t(default_title)
      self.lines = a.lines or {}
    end,
    update = function(self, dt) self.t = self.t + dt end,
    ui = function(self)
      local app = moon.app
      local sw, sh = g.dimensions()
      g.set_color(0x0b0d18ff)
      g.rect("fill", 0, 0, sw, sh)
      heading(self.heading, math.floor(sh * 0.22), math.floor(theme_size() * 2.2))
      local _, lh = g.text_size("Ag")
      for i, line in ipairs(self.lines) do
        g.print(line, 0, math.floor(sh * 0.22 + theme_size() * 2.6 + (i - 1) * (lh + 3)), { width = sw, align = "center" })
      end
      if self.t < (self.args and self.args.delay or 1.0) then return end
      local items = {}
      if not (self.args and self.args.retry == false) then
        items[#items + 1] = { t("retry"), function() app.retry() end }
      end
      items[#items + 1] = { t("title"), function() app.go_title() end }
      menu(self, items, { offset = sh * 0.18 })
    end,
  }
end

M.gameover = result_screen("game_over")
M.victory = result_screen("victory")

-- ------------------------------------------------------------------ credits

M.credits = {
  load = function(self) self.t = 0 end,
  update = function(self, dt)
    self.t = self.t + dt
    if self.t > 0.5 and (ui.back() or moon.input.pressed("confirm") or moon.input.pressed("cancel")) then
      moon.app.back_or_title()
    end
  end,
  ui = function(self)
    local sw, sh = g.dimensions()
    g.set_color(0x0b0d18ff)
    g.rect("fill", 0, 0, sw, sh)
    local lines = (self.args and self.args.lines) or moon.app.conf.credits or { moon.app.conf.title or "", "", "Made with moon2d" }
    local _, lh = g.text_size("Ag")
    local y = sh - self.t * 18
    heading(t("credits"), math.floor(y), math.floor(theme_size() * 1.8))
    for i, line in ipairs(lines) do
      g.print(line, 0, math.floor(y + theme_size() * 3 + i * (lh + 4)), { width = sw, align = "center" })
    end
    if y + theme_size() * 3 + (#lines + 2) * (lh + 4) < 0 then self.t = 0 end
  end,
}

-- ------------------------------------------------------------------ loading

M.loading = {
  update = function(self)
    if moon.assets.update() and (self.min_t or 0) <= 0 then
      local a = self.args or {}
      moon.app.go(a.next or moon.app.conf.start or "play", a.next_args, { transition = "fade" })
    end
    self.min_t = (self.min_t or 0.2) - moon.sys.tick_dt()
  end,
  ui = function(self)
    local sw, sh = g.dimensions()
    g.set_color(0x0b0d18ff)
    g.rect("fill", 0, 0, sw, sh)
    local w = math.floor(sw * 0.5)
    moon.hud.bar(math.floor((sw - w) / 2), math.floor(sh * 0.6), w, 4, moon.assets.progress(), 1)
    g.print(t("loading"), 0, math.floor(sh * 0.6) - theme_size() - 6, { width = sw, align = "center" })
  end,
}

-- ------------------------------------------------------------------ confirm

M.confirm = {
  modal = true,
  update = function(self)
    if self._age and self._age > 1 and ui.back() then
      moon.app.back()
      if self.args and self.args.no then self.args.no() end
    end
    self._age = (self._age or 0) + 1
  end,
  ui = function(self)
    local a = self.args or {}
    dim()
    local sw, sh = g.dimensions()
    local w = math.floor(sw * 0.6)
    ui.begin()
    ui.panel(panel_x(w), math.floor(sh * 0.3), w, nil, { id = "confirm:panel" })
    ui.label(a.text or "?")
    ui.space(2)
    ui.row(2)
    if ui.button(a.yes_label or t("yes"), { id = "confirm:yes" }) then
      moon.app.back()
      if a.yes then a.yes() end
    end
    if ui.button(a.no_label or t("no"), { id = "confirm:no" }) then
      moon.app.back()
      if a.no then a.no() end
    end
    ui.end_panel()
    if not self._focused then
      ui.focus("confirm:no")
      self._focused = true
    end
    ui.finish()
  end,
}

return M
