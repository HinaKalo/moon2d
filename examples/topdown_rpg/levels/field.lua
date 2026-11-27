-- The east field (co-op): open ground, a few trees, slimes all night long.
return {
  tile = 16,
  legend = { ["#"] = "wall", ["~"] = "solid", T = "tree", s = "slime" },
  colors = { ["#"] = 0x566c86ff, ["~"] = 0x3b5dc9ff },
  background = 0x2f8a5cff,
  map = {
    "######################",
    "#            ~~~     #",
    "#   T        ~~~  s  #",
    "#                    #",
    "#       s      T     #",
    "#  T                 #",
    "#             s      #",
    "#      T             #",
    "#                 T  #",
    "######################",
  },
}
