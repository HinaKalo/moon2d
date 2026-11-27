-- The village. # wall  ~ water  T tree  L lantern  D door  M Mira  E elder  W well  P you
-- s a slime (they only come out at night; the scene hides them by day).
return {
  tile = 16,
  legend = {
    ["#"] = "wall", ["~"] = "solid",
    T = "tree", L = "lantern", D = "door", M = "mira", E = "elder", W = "well", P = "player", s = "slime",
  },
  colors = { ["#"] = 0x566c86ff, ["~"] = 0x3b5dc9ff },
  background = 0x38b764ff,
  entities = { { "cat", x = 236, y = 178 } },      -- curled up beside the well
  map = {
    "##############################",
    "#            ~~~~           T#",
    "#  ####      ~~~~    ####    #",
    "#  #  #  L   ~~~~  L #  #    #",
    "#  #  #              #  #  s #",
    "#  ##D#    M         ##D#    #",
    "#                          T #",
    "# T    L   P      E      L s #",
    "#                            #",
    "#    ####           ###   s  #",
    "#    #  #    W      # #  T   #",
    "#    ##D#           #D#      #",
    "#  T       L     L        s  #",
    "#                            #",
    "##############################",
  },
}
