-- A game route next to the built-in services: path parameters, query, JSON body, auth.
return {
  ["GET /api/hello/:name"] = function(req)
    return { hello = req.params.name, shout = req.query.shout == "1" }
  end,
  ["POST /api/echo"] = { auth = true, handler = function(req)
    return { you = req.user.id, got = req.json }
  end },
  ["GET /api/visits"] = function(req, res)
    local db = require("moon.backend").db
    db:exec("INSERT INTO visits (at) VALUES (?)", { os.time() })
    return { visits = db:value("SELECT COUNT(*) FROM visits") }
  end,
}
