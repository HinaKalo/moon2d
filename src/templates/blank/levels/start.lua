-- A level as text: each character is a cell (legend below). "wall" cells are solid;
-- names of prefabs spawn that prefab there. Use LDtk or Tiled files (levels/*.ldtk|.tmj) later.
return {
  tile = 16,
  legend = { ["#"] = "wall", P = "player" },
  map = {
    "##########################",
    "#                        #",
    "#   P                    #",
    "#          ####          #",
    "#          #             #",
    "#          #      ###    #",
    "#                        #",
    "#                        #",
    "#                        #",
    "##########################",
  },
}
