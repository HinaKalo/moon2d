-- The online room: rollback mode. It starts the match when both seats are taken, relays inputs
-- and compares the clients' state hashes (moon.netplay host).
return { mode = "rollback", players = 2, linger = 10 }
