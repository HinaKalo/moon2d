-- Procedural sound effects (moon.audio.synth), shared by the prefabs.
local audio = moon.audio
return {
  jump = audio.synth({ wave = "square", freq = 330, slide = 900, sustain = 0.05, decay = 0.08, volume = 0.3, duty = 0.25 }),
  coin = audio.synth({ wave = "square", freq = 988, arp = 1.5, arp_time = 0.05, sustain = 0.08, decay = 0.12, volume = 0.3 }),
  stomp = audio.synth({ wave = "noise", freq = 400, slide = -600, sustain = 0.02, decay = 0.12, volume = 0.4 }),
  hurt = audio.synth({ wave = "saw", freq = 220, slide = -300, sustain = 0.1, decay = 0.2, volume = 0.4 }),
  win = audio.synth({ wave = "triangle", freq = 523, arp = 1.335, arp_time = 0.12, sustain = 0.25, decay = 0.3, volume = 0.5 }),
}
