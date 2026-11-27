-- A rollback room: it starts the match when both seats are taken, then only relays inputs and
-- compares the state hashes the clients report.
return { mode = "rollback", players = 2, linger = 2 }
