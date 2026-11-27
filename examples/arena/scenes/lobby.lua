-- The menu: local 2P, quick match, a private room with a code, or joining one.
local ui = moon.ui

return {
  background = 0x1a1c2cff,
  pausable = false,

  load = function(self)
    self.code = moon.prefs.get("last_code", "")
    self.url = moon.prefs.get("server_url", (moon.conf.online or {}).url or "ws://127.0.0.1:7777/ws")
  end,

  ui = function(self)
    ui.begin()
    ui.panel(80, 10, 160, 0)
    if ui.button("Local 2 players") then moon.app.go("match", { mode = "local" }) end
    if ui.button("Online: quick match") then moon.app.go("match", { mode = "online", join = { mode = "quick" }, url = self.url }) end
    if ui.button("Online: private room") then moon.app.go("match", { mode = "online", join = { mode = "create" }, url = self.url }) end
    ui.row(2)
    self.code = ui.input("Code", self.code)
    if ui.button("Join") and #self.code >= 4 then
      moon.prefs.set("last_code", self.code:upper())
      moon.app.go("match", { mode = "online", join = { code = self.code:upper() }, url = self.url })
    end
    local url = ui.input("Server", self.url)
    if url ~= self.url then
      self.url = url
      moon.prefs.set("server_url", url)
    end
    if ui.button("Settings") then moon.app.push("settings") end
    ui.end_panel()
    ui.finish()
  end,
}
