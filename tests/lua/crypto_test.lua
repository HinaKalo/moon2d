-- moon.crypto: passwords, tokens, digests.
local t = moon.test
local describe, it, expect = t.describe, t.it, t.expect

describe("moon.crypto", function()
  it("hashes and verifies passwords (salted)", function()
    local h1 = moon.crypto.hash_password("correct horse")
    local h2 = moon.crypto.hash_password("correct horse")
    expect(h1:sub(1, 10)).to_be("$argon2id$")
    expect(h1 ~= h2).to_be(true)
    expect(moon.crypto.verify_password(h1, "correct horse")).to_be(true)
    expect(moon.crypto.verify_password(h1, "wrong")).to_be(false)
    expect(moon.crypto.verify_password("garbage", "x")).to_be(false)
  end)

  it("makes random tokens and digests", function()
    local a, b = moon.crypto.token(), moon.crypto.token(8)
    expect(#a).to_be(64)
    expect(#b).to_be(16)
    expect(a:match("^[0-9a-f]+$") ~= nil).to_be(true)
    expect(moon.crypto.sha256("abc")).to_be("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    expect(moon.crypto.hmac_sha256("key", "The quick brown fox jumps over the lazy dog"))
      .to_be("f7bc83f430538424b13298e6aa6fb143ef4d59a14946175997479dbc2d1a3cd8")
    expect(moon.crypto.equal("same", "same")).to_be(true)
    expect(moon.crypto.equal("same", "diff")).to_be(false)
    expect(moon.crypto.equal("a", "ab")).to_be(false)
    expect(moon.crypto.sha256_file("no/such/file")).to_be(nil)
  end)
end)
