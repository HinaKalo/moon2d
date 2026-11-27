-- One character per 16px cell: walls, the player, the elder, slimes and a chest
return {
  tile = 16,
  legend = { ["#"] = "wall", P = "player", E = "elder", s = "slime", C = "chest" },
  colors = { ["#"] = 0x3b5d38ff },
  map = {
    "##############################",
    "#                            #",
    "#   E          ####     s    #",
    "#              #             #",
    "#   P          #    s        #",
    "#                         C  #",
    "#      #####          s      #",
    "#                            #",
    "#            s        ####   #",
    "##############################",
  },
}
