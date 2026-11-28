-- Wildwood — the large-world survival flagship (Phase 1): a generated island of a few hundred
-- tiles a side with tens of thousands of trees, tufts, bushes and rocks (moon.props), chunked
-- sleeping entities (rabbits), a runtime terrain with transitions (moon.terrain), gathering,
-- regrowth, day and night, and saves of the whole world. `-- play` skips the title, `-- seed N`
-- picks the world, `-- size N` its width in cells.
return {
  title = "Wildwood",
  subtitle = "WASD move   space gather   esc menu",
  identity = "moon2d-survival",
  width = 480, height = 270, scale = 3,
  start = "play",
  hires_text = true,
  background = 0x29366fff,
  controls = { act = { "space", "j", "pad:x" } },
  state = { day = 1 },
}
