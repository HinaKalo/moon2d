-- The match state (KOs per player, the winner) as an entity, so rollback snapshots include it.
return {
  tags = { "match" },
  net = false,
  hidden = true,
}
