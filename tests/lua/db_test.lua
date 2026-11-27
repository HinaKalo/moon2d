-- moon.db on an in-memory SQLite database.
local t = moon.test
local describe, it, expect = t.describe, t.it, t.expect

describe("moon.db", function()
  it("creates, inserts with positional and named parameters, and queries rows", function()
    expect(moon.db.available()).to_be(true)
    local db = moon.db.open(":memory:")
    db:exec([[
      CREATE TABLE scores (id INTEGER PRIMARY KEY, name TEXT NOT NULL, score INTEGER, ratio REAL, note TEXT);
      CREATE INDEX scores_by_score ON scores (score);
    ]])
    local changed, id = db:exec("INSERT INTO scores (name, score, ratio) VALUES (?, ?, ?)", { "ada", 120, 0.5 })
    expect(changed).to_be(1)
    expect(id).to_be(1)
    db:exec("INSERT INTO scores (name, score, ratio, note) VALUES (:name, :score, :ratio, :note)",
      { name = "bob", score = 90, ratio = 1.25, note = "hi" })
    local rows = db:query("SELECT * FROM scores ORDER BY score DESC")
    expect(#rows).to_be(2)
    expect(rows[1].name).to_be("ada")
    expect(rows[1].score).to_be(120)
    expect(math.type(rows[1].score)).to_be("integer")
    expect(rows[1].ratio).to_be(0.5)
    expect(rows[1].note).to_be(nil)
    expect(rows[2].note).to_be("hi")
    expect(db:one("SELECT name FROM scores WHERE score < ?", { 100 }).name).to_be("bob")
    expect(db:one("SELECT name FROM scores WHERE score > 1000")).to_be(nil)
    expect(db:value("SELECT COUNT(*) FROM scores")).to_be(2)
    expect(db:value("SELECT 1 WHERE 0")).to_be(nil)
    db:close()
  end)

  it("commits transactions and rolls back on error", function()
    local db = moon.db.open(":memory:")
    db:exec("CREATE TABLE kv (k TEXT PRIMARY KEY, v TEXT)")
    local r = db:transaction(function()
      db:exec("INSERT INTO kv VALUES ('a', '1')")
      return "done"
    end)
    expect(r).to_be("done")
    local ok, err = pcall(db.transaction, db, function()
      db:exec("INSERT INTO kv VALUES ('b', '2')")
      error("boom")
    end)
    expect(ok).to_be(false)
    expect(tostring(err):find("boom") ~= nil).to_be(true)
    expect(db:value("SELECT COUNT(*) FROM kv")).to_be(1)
    -- constraint errors come back as Lua errors with SQLite's message
    local ok2, err2 = pcall(db.exec, db, "INSERT INTO kv VALUES ('a', 'x')")
    expect(ok2).to_be(false)
    expect(tostring(err2):find("UNIQUE") ~= nil).to_be(true)
    -- a closed database refuses politely
    db:close()
    expect((pcall(db.query, db, "SELECT 1"))).to_be(false)
  end)

  it("keeps a file database in the save directory", function()
    local db = moon.db.open("test-db/t.db")
    db:exec("CREATE TABLE IF NOT EXISTS n (x INTEGER)")
    db:exec("DELETE FROM n")
    db:exec("INSERT INTO n VALUES (?)", { 7 })
    db:close()
    local again = moon.db.open("test-db/t.db")
    expect(again:value("SELECT x FROM n")).to_be(7)
    again:close()
    expect((pcall(moon.db.open, "../escape.db"))).to_be(false)
  end)
end)
