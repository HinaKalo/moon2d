# moon2d API reference

Generated from the native module declarations (`zig build docs`). Lua runtime modules
(`moon.tween`, `moon.ui`, `moon.scene`, ...) are documented in their source under
`src/runtime/moon/`.

Colors (`color`) accept `0xRRGGBBAA`, `"#rrggbb[aa]"`, a name like `"red"`, or `{r,g,b,a}` in 0..1.

## moon.sys

| function | params | returns | description |
|---|---|---|---|
| `native_times` | `` | `{prepare: number, present: number, after: number}` | Milliseconds the engine spent outside Lua in the last frame: hot reload and input (prepare), GPU submit and vsync (present), audio and screenshots (after). |
| `time` | `` | `number` | Seconds since start (advances in fixed ticks; deterministic). |
| `dt` | `` | `number` | Duration of the last rendered frame in seconds. |
| `tick_dt` | `` | `number` | Fixed tick duration in seconds (1/tick_rate). |
| `alpha` | `` | `number` | Interpolation factor 0..1 between the last two ticks (use in draw). |
| `frame` | `` | `integer` | Rendered frame counter. |
| `tick` | `` | `integer` | Fixed tick counter. |
| `fps` | `` | `integer` | Frames per second. |
| `quit` | `code?: integer` | `` | Quit after the current frame (with a process exit code, for tools and tests). |
| `reload` | `` | `` | Reload all Lua code after the current frame (like a hot reload). |
| `platform` | `` | `'windows'\|'linux'\|'macos'\|'web'` | Platform name. |
| `args` | `` | `string[]` | Extra command-line arguments passed to the game. |
| `memory` | `` | `number` | Lua memory use in KiB. |
| `clock` | `` | `number` | High resolution wall clock in seconds (for profiling, not gameplay). |
| `clipboard` | `` | `string` | Clipboard text. |
| `set_clipboard` | `text: string` | `` | Set clipboard text. |
| `open_url` | `url: string` | `` | Open a URL in the browser. |
| `window_size` | `` | `integer, integer` | Window size in screen pixels. |
| `set_window_size` | `w: integer, h: integer` | `` | Resize the window. |
| `set_title` | `title: string` | `` | Window title. |
| `fullscreen` | `on?: boolean` | `` | Enter/leave fullscreen (toggle without argument). |
| `is_fullscreen` | `` | `boolean` | Fullscreen state. |
| `focused` | `` | `boolean` | Window has focus. |
| `set_tick_rate` | `hz: integer` | `` | Change the fixed update rate (0 = one variable update per frame). |
| `log` | `level: 'debug'\|'info'\|'warn'\|'err', msg: string` | `` | Write to the log (shown in the console overlay). |
| `log_lines` | `n?: integer` | `{level: string, text: string}[]` | Most recent log lines (oldest first). |
| `identity` | `` | `string` | Save identity (folder name) from conf.lua. |

## moon.gfx

| function | params | returns | description |
|---|---|---|---|
| `image` | `path: string, opts?: {filter?: 'nearest'\|'linear'}` | `moon.Image` | Load an image (cached by path, hot-reloaded on change). |
| `new_image` | `w: integer, h: integer, rgba?: string\|fun(x: integer, y: integer): color` | `moon.Image` | Create an image from raw RGBA bytes or a per-pixel function. |
| `frame_stats` | `` | `integer, integer` | Sprites drawn in the last frame and how often the texture changed between them (each change splits a GPU batch; atlases keep it low). |
| `atlas` | `images: moon.Image[], opts?: {padding?: integer, max_width?: integer}` | `moon.Image, {x: integer, y: integer, w: integer, h: integer}[]` | Pack images into one texture (shelf packing, tallest first) so sprites from all of them draw in one batch. Returns the atlas and where each input image landed (same order). The same images give the same layout everywhere (the pixels are copied only where there is a GPU). |
| `aseprite` | `path: string` | `{image: moon.Image, width: integer, height: integer, frames: {x: integer, y: integer, w: integer, h: integer, duration: number}[], tags: {name: string, from: integer, to: integer, direction: string, ['repeat']: integer}[], slices: {name: string, x: integer, y: integer, w: integer, h: integer, center?: integer[], pivot?: integer[]}[]}` | Load an .aseprite/.ase file directly: visible layers composited into a sprite sheet image, frame rectangles and durations (seconds), tags (1-based frames; direction forward\|reverse\|pingpong\|pingpong_reverse) and slices (first key; 9-slice center and pivot). |
| `canvas` | `w: integer, h: integer, opts?: {filter?: 'nearest'\|'linear'}` | `moon.Canvas` | Create an off-screen render target. |
| `shader` | `source: string` | `moon.Shader` | Create a pixel shader. Write `vec4 effect(vec4 color, sampler2D tex, vec2 uv, vec2 px)`; full GLSL (with #version) is used as is. Uniforms moon_time and moon_resolution are provided. |
| `batch` | `img: moon.Image\|moon.Canvas` | `moon.Batch` | Sprite batch: many sprites of one texture, drawn in a single call from Zig. |
| `font` | `path: string, size?: integer` | `moon.Font` | Load a TTF/OTF font. Glyphs (including CJK) are baked on demand. |
| `clear` | `c?: color` | `` | Clear the current target (default: the clear color). |
| `set_color` | `c: color` | `` | Tint for subsequent drawing. |
| `get_color` | `` | `integer` | Current tint as 0xRRGGBBAA. |
| `rgba` | `r: number, g: number, b: number, a?: number` | `integer` | Pack 0..1 components into 0xRRGGBBAA. |
| `hsl` | `h: number, s: number, l: number, a?: number` | `integer` | Color from hue (0..1), saturation, lightness. |
| `line_width` | `w?: number` | `number` | Set (and return) the width used by line shapes. |
| `set_font` | `f?: moon.Font` | `` | Font for print (nil = default font). |
| `get_font` | `` | `moon.Font?` | Current font set with set_font. |
| `blend` | `mode: 'alpha'\|'add'\|'multiply'\|'add_colors'\|'subtract'\|'premultiplied'\|'replace'` | `` | Blend mode for subsequent drawing. |
| `set_shader` | `sh?: moon.Shader` | `` | Shader for subsequent drawing (nil = default). |
| `set_canvas` | `cv?: moon.Canvas` | `` | Draw into a canvas (nil = back to the main canvas). Resets the transform. |
| `clip` | `x?: number, y?: number, w?: number, h?: number` | `` | Scissor rectangle in target pixels; no arguments disables clipping. |
| `push` | `` | `` | Push the transform. |
| `pop` | `` | `` | Pop the transform. |
| `translate` | `x: number, y: number` | `` | Translate subsequent drawing. |
| `rotate` | `r: number` | `` | Rotate (radians). |
| `scale` | `sx: number, sy?: number` | `` | Scale. |
| `origin` | `` | `` | Reset the transform to identity. |
| `draw` | `img: moon.Image\|moon.Canvas, x: number, y: number, r?: number, sx?: number, sy?: number, ox?: number, oy?: number` | `` | Draw a whole image. Negative scale flips. (ox, oy) is the origin in image pixels. |
| `draw_quad` | `img: moon.Image\|moon.Canvas, qx: number, qy: number, qw: number, qh: number, x: number, y: number, r?: number, sx?: number, sy?: number, ox?: number, oy?: number` | `` | Draw a sub-rectangle of an image. |
| `rect` | `mode: 'fill'\|'line', x: number, y: number, w: number, h: number, radius?: number` | `` | Rectangle, optionally rounded. |
| `circle` | `mode: 'fill'\|'line', x: number, y: number, r: number` | `` | Circle. |
| `ellipse` | `mode: 'fill'\|'line', x: number, y: number, rx: number, ry: number` | `` | Ellipse. |
| `arc` | `mode: 'fill'\|'line', x: number, y: number, r: number, a1: number, a2: number` | `` | Pie/arc between angles a1..a2 (radians). |
| `line` | `x1: number, y1: number, x2: number, y2: number, ...: number` | `` | Polyline through the given points (or one table of numbers). |
| `polygon` | `mode: 'fill'\|'line', ...: number` | `` | Convex polygon from x,y pairs (or one table of numbers). |
| `triangle` | `mode: 'fill'\|'line', x1: number, y1: number, x2: number, y2: number, x3: number, y3: number` | `` | Triangle (any winding). |
| `point` | `x: number, y: number` | `` | Single pixel. |
| `gradient` | `x: number, y: number, w: number, h: number, top: color, bottom: color, horizontal?: boolean` | `` | Rectangle with a two-color gradient. |
| `print` | `text: any, x: number, y: number, opts?: {font?: moon.Font, size?: number, color?: color, align?: 'left'\|'center'\|'right', width?: number, r?: number, outline?: color, outline_size?: number}` | `number` | Draw text. With `width` the text wraps; align is relative to x..x+width (or to x without width). `outline` draws an outline `outline_size` px thick (default 1, or half a canvas pixel with conf.hires_text). Glyphs are baked at the exact size drawn. Returns the height drawn. |
| `text_size` | `text: string, font?: moon.Font, size?: number` | `number, number` | Width and height of text. |
| `wrap` | `text: string, width: number, font?: moon.Font, size?: number` | `string[]` | Wrapped lines of text. |
| `width` | `` | `integer` | Virtual (game) width. |
| `height` | `` | `integer` | Virtual (game) height. |
| `dimensions` | `` | `integer, integer` | Virtual width and height. |
| `set_post` | `...: moon.Shader` | `` | Post-processing chain applied when the frame is presented (no arguments clears it). |
| `set_clear_color` | `c: color, letterbox?: color` | `` | Color the main canvas is cleared to each frame, and the letterbox bars color. |
| `screenshot` | `path: string` | `boolean` | Save the frame as shown (canvas, hi-res text, ui layer, overlays), cropped to the game area, as PNG into the save directory. |
| `to_virtual` | `sx: number, sy: number` | `number, number` | Convert window coordinates to virtual coordinates. |
| `view` | `` | `number, number, number, number` | Where the game canvas sits in the window: x, y, scale_x, scale_y (for overlays drawn in window space). |
| `ui_begin` | `` | `` | In moon.overlay: draw in canvas coordinates straight to the window, above the canvas and its text (menus, HUD), with sharp text. End with ui_end(). |
| `ui_end` | `` | `` | End ui_begin(). |

### moon.Image

| method | params | returns | description |
|---|---|---|---|
| `:width` | `` | `integer` | Width in pixels. |
| `:height` | `` | `integer` | Height in pixels. |
| `:size` | `` | `integer, integer` | Width and height. |
| `:set_filter` | `filter: 'nearest'\|'linear'` | `` | Sampling filter. |
| `:set_wrap` | `wrap: 'clamp'\|'repeat'\|'mirror_repeat'` | `` | Wrap mode for texture coordinates outside 0..1. |
| `:replace` | `rgba: string` | `` | Replace all pixels with raw RGBA bytes (#rgba == w*h*4). |
| `:path` | `` | `string?` | File the image was loaded from. |

### moon.Canvas

| method | params | returns | description |
|---|---|---|---|
| `:width` | `` | `integer` | Width in pixels. |
| `:height` | `` | `integer` | Height in pixels. |
| `:size` | `` | `integer, integer` | Width and height. |
| `:set_filter` | `filter: 'nearest'\|'linear'` | `` | Sampling filter when the canvas is drawn. |
| `:render` | `fn: fun(), clear?: color` | `` | Draw into the canvas: sets it as target, optionally clears, calls fn, restores the previous target. |
| `:save` | `path: string` | `boolean` | Write the canvas as PNG into the save directory. |

### moon.Shader

| method | params | returns | description |
|---|---|---|---|
| `:send` | `name: string, ...: number\|moon.Image\|moon.Canvas\|number[]` | `` | Set a uniform: 1-4 numbers (float..vec4), an array table (float[]), or a texture. |
| `:send_int` | `name: string, ...: integer` | `` | Set an int/ivec uniform. |
| `:has` | `name: string` | `boolean` | Whether the uniform exists (unused uniforms are optimized away). |

### moon.Batch

| method | params | returns | description |
|---|---|---|---|
| `:set_quad` | `i: integer, qx: number, qy: number, qw: number, qh: number` | `` | Change the source rectangle of a sprite (animation frames). |
| `:set_tint` | `i: integer, c: color` | `` | Change the tint of one sprite. |
| `:remove` | `i: integer` | `integer` | Remove a sprite by moving the last one into its place; returns the index that moved (0 if none). |
| `:draw_view` | `x: number, y: number, w: number, h: number, ox?: number, oy?: number` | `integer` | Draw only sprites whose position lies within the rectangle grown by their size (camera culling); returns how many were drawn. |
| `:add` | `x: number, y: number, r?: number, sx?: number, sy?: number, ox?: number, oy?: number` | `integer` | Add a sprite using the whole image; returns its index. |
| `:add_quad` | `qx: number, qy: number, qw: number, qh: number, x: number, y: number, r?: number, sx?: number, sy?: number, ox?: number, oy?: number` | `integer` | Add a sub-rectangle sprite; returns its index. |
| `:set` | `i: integer, x: number, y: number, r?: number, sx?: number, sy?: number` | `` | Move/transform an existing sprite. |
| `:color` | `c: color` | `` | Tint used by subsequent add calls. |
| `:clear` | `` | `` | Remove all sprites. |
| `:count` | `` | `integer` | Number of sprites. |
| `:draw` | `x?: number, y?: number` | `` | Draw all sprites with an optional offset. |

### moon.Font

| method | params | returns | description |
|---|---|---|---|
| `:height` | `` | `number` | Line height in pixels at the font's base size. |
| `:width` | `text: string, size?: number` | `number` | Width of `text` in pixels. |
| `:size` | `` | `integer` | Base size the font was loaded at. |
| `:preload` | `text: string` | `` | Bake all glyphs of `text` now at the sizes in use (avoids the tiny cost on first draw). |
| `:set_line_height` | `factor: number` | `` | Line height as a multiple of the font size (default 1.2). |
| `:set_spacing` | `px: number` | `` | Extra spacing between glyphs. |
| `:set_filter` | `filter: 'nearest'\|'linear'` | `` | Texture filter of the glyph atlases. |

## moon.input

| function | params | returns | description |
|---|---|---|---|
| `bind` | `action: string, sources: string[]` | `` | Bind an action to sources: 'key:space', 'space', 'shift', 'mouse:left', 'pad:a', 'pad2:start', 'axis:leftx-', 'axis:lt'. Replaces previous bindings. |
| `unbind` | `action: string` | `` | Remove an action. |
| `bindings` | `action: string` | `string[]` | Sources bound to an action (for saving or showing prompts). |
| `actions` | `` | `string[]` | All bound action names. |
| `down` | `action: string` | `boolean` | Action is held this tick. |
| `pressed` | `action: string, buffer?: integer` | `boolean` | Action went down this tick, or within the last `buffer` ticks and not consumed. |
| `released` | `action: string` | `boolean` | Action went up this tick. |
| `value` | `action: string` | `number` | Analog value 0..1 (1 for digital sources). |
| `held` | `action: string` | `integer` | Number of ticks the action has been held (0 when up). |
| `consume` | `action: string` | `` | Mark the current (buffered) press as used: `pressed` returns false until the next press, and the action's keys/buttons no longer report this press to raw queries (key_pressed, mouse_pressed, pad_pressed) this tick. |
| `consume_raw` | `source: string` | `` | Consume one raw source ('key:escape', 'pad:b', 'mouse:left') for this tick. |
| `axis` | `neg: string, pos: string` | `number` | value(pos) - value(neg), in -1..1. |
| `vector` | `left: string, right: string, up: string, down: string` | `number, number` | 2D direction from four actions, length clamped to 1. |
| `key_down` | `key: string` | `boolean` | Raw key held (not recorded in replays). |
| `key_pressed` | `key: string` | `boolean` | Raw key went down this tick. |
| `key_released` | `key: string` | `boolean` | Raw key went up this tick. |
| `key_repeat` | `key: string` | `boolean` | Raw key pressed or auto-repeated (text editing). |
| `mouse` | `` | `number, number` | Mouse position in virtual (game) coordinates. |
| `mouse_down` | `button?: 'left'\|'right'\|'middle'` | `boolean` | Mouse button held. |
| `mouse_pressed` | `button?: 'left'\|'right'\|'middle'` | `boolean` | Mouse button went down this tick. |
| `mouse_released` | `button?: 'left'\|'right'\|'middle'` | `boolean` | Mouse button went up this tick. |
| `wheel` | `` | `number, number` | Wheel movement since the previous tick (x, y). |
| `pad_down` | `button: string, pad?: integer` | `boolean` | Raw gamepad button (pad 1..4, default any). |
| `pad_pressed` | `button: string, pad?: integer` | `boolean` | Raw gamepad button went down this tick (honors consume). |
| `pad_axis` | `axis: 'leftx'\|'lefty'\|'rightx'\|'righty'\|'lt'\|'rt', pad?: integer` | `number` | Raw gamepad axis value. |
| `pad_connected` | `pad?: integer` | `boolean` | Gamepad is connected (default pad 1). |
| `pad_name` | `pad?: integer` | `string?` | Gamepad name. |
| `rumble` | `pad: integer, left: number, right: number, seconds: number` | `` | Gamepad vibration. |
| `text` | `` | `string` | UTF-8 text typed since the previous call (consumes it). |
| `last_device` | `` | `'keyboard'\|'mouse'\|'gamepad'` | Device used most recently (for button prompts). |
| `listen` | `start?: boolean` | `string?` | Rebinding helper: listen(true) starts, then listen() returns the next pressed source like 'key:x' or 'pad:a'. |
| `set_deadzone` | `dz: number` | `` | Analog stick deadzone (default 0.25). |
| `set_cursor` | `name: 'default'\|'arrow'\|'ibeam'\|'crosshair'\|'pointing_hand'\|'resize_ew'\|'resize_ns'\|'resize_all'\|'not_allowed'` | `` | Mouse cursor shape. |
| `show_cursor` | `visible: boolean` | `` | Show or hide the mouse cursor. |
| `touches` | `` | `{x: number, y: number, id: integer}[]` | Active touch points in virtual coordinates. |
| `tick` | `` | `integer` | Index of the current input tick. |
| `replaying` | `` | `boolean` | True while a recording is being replayed. |
| `record_hash` | `hash: integer` | `` | Record (or verify, during replay) a state hash for this tick. |

## moon.audio

| function | params | returns | description |
|---|---|---|---|
| `sound` | `path: string, opts?: {voices?: integer}` | `moon.Sound` | Load a sound effect (wav/ogg/mp3/flac/qoa), cached by path. `voices` = how many copies can overlap (default 4). |
| `music` | `path: string` | `moon.Music` | Open a streamed music track (ogg/mp3/wav/flac/qoa/xm/mod). Loops by default. |
| `synth` | `params?: {wave?: 'square'\|'sine'\|'saw'\|'triangle'\|'noise', freq?: number, slide?: number, slide_accel?: number, attack?: number, sustain?: number, decay?: number, volume?: number, duty?: number, vibrato?: number, vibrato_speed?: number, arp?: number, arp_time?: number, lowpass?: number, seed?: integer, voices?: integer}` | `moon.Sound` | Generate a sound effect procedurally (jumps, coins, lasers, hits) without asset files. |
| `volume` | `bus: 'master'\|'music'\|'sfx'` | `number` | Volume of a bus. |
| `set_volume` | `bus: 'master'\|'music'\|'sfx', v: number` | `` | Set a bus volume (0..1). |
| `stop_all` | `` | `` | Stop all music streams. |
| `available` | `` | `boolean` | An audio device is open. |

### moon.Sound

| method | params | returns | description |
|---|---|---|---|
| `:play` | `opts?: {volume?: number, pitch?: number, pan?: number}` | `` | Play on the next free voice (pan 0 = left, 0.5 = center, 1 = right). |
| `:stop` | `` | `` | Stop all voices. |
| `:is_playing` | `` | `boolean` | Any voice is playing. |
| `:set_volume` | `v: number` | `` | Base volume of this sound (0..1). |
| `:duration` | `` | `number` | Length in seconds. |

### moon.Music

| method | params | returns | description |
|---|---|---|---|
| `:play` | `fade_in?: number` | `` | Start from the beginning, optionally fading in over seconds. |
| `:stop` | `fade_out?: number` | `` | Stop, optionally fading out over seconds first. |
| `:pause` | `` | `` | Pause. |
| `:resume` | `` | `` | Resume after pause. |
| `:is_playing` | `` | `boolean` | Playing (not paused/stopped). |
| `:set_volume` | `v: number` | `` | Volume 0..1 (cancels a running fade). |
| `:volume` | `` | `number` | Current volume. |
| `:set_pitch` | `p: number` | `` | Playback speed/pitch. |
| `:set_loop` | `loop: boolean` | `` | Loop at the end (default true). |
| `:seek` | `seconds: number` | `` | Jump to a position. |
| `:position` | `` | `number` | Current position in seconds. |
| `:length` | `` | `number` | Length in seconds. |
| `:fade` | `to: number, seconds: number` | `` | Fade the volume to `to` over time. |

## moon.fs

| function | params | returns | description |
|---|---|---|---|
| `read` | `path: string` | `string?, string?` | Contents of a game file, or nil and an error message. |
| `exists` | `path: string` | `boolean` | A game file or directory exists. |
| `is_dir` | `path: string` | `boolean` | Path is a directory. |
| `list` | `dir?: string` | `{name: string, dir: boolean}[]` | Entries of a game directory (merged over all mounts, sorted). |
| `write_save` | `name: string, data: string` | `boolean, string?` | Atomically write a save file (checksummed; the previous version is kept as .bak). |
| `write_save_async` | `name: string, data: string, callback?: fun(ok: boolean, err?: string)` | `integer` | write_save on a background thread (no hitch for big saves); `callback(ok, err)` runs at the start of a later tick. Saves still queued at exit are written before the program ends. Returns the job id. |
| `read_save` | `name: string` | `string?, boolean\|string` | Read a save: data and whether it came from the backup, or nil and an error. |
| `save_exists` | `name: string` | `boolean` | Save file exists. |
| `remove_save` | `name: string` | `` | Delete a save (and its backup). |
| `list_saves` | `dir?: string` | `string[]` | Save file names in a save sub-directory. |
| `write_raw` | `name: string, data: string` | `boolean, string?` | Write a plain file into the save directory (settings, exports). |
| `read_raw` | `name: string` | `string?` | Read a plain file from the save directory. |
| `save_dir` | `` | `string?` | Absolute path of the save directory. |
| `write_game` | `path: string, data: string` | `boolean, string?` | Development tools: write a file into the game folder (not for packed games or the web). |
| `mount` | `path: string` | `boolean, string?` | Mount a sub-folder of the game folder over the game (mods): its files win from now on. |

## moon.json

| function | params | returns | description |
|---|---|---|---|
| `encode` | `value: any, pretty?: boolean` | `string` | Encode tables/strings/numbers/booleans. Tables with keys 1..n become arrays; empty tables become {}. |
| `decode` | `text: string` | `any` | Decode JSON. Object keys that spell an integer ("12", "-3") become integer keys, so tables with gaps round-trip. Raises an error with the position on invalid input. |
| `read` | `path: string` | `any` | Read and decode a JSON game file. |

## moon.rng

| function | params | returns | description |
|---|---|---|---|
| `new` | `seed?: integer` | `moon.Rng` | New random stream (default seed: the game seed, see moon.seed). |
| `noise` | `x: number, y?: number, z?: number` | `number` | Perlin noise in about -1..1. |
| `fbm` | `x: number, y: number, octaves?: integer, lacunarity?: number, gain?: number` | `number` | Fractal (layered) noise. |
| `int` | `a: integer, b?: integer` | `integer` | Integer from the default stream. |
| `float` | `a?: number, b?: number` | `number` | Float from the default stream. |
| `chance` | `p: number` | `boolean` | Bernoulli trial on the default stream. |
| `seed` | `seed: integer` | `` | Reseed the default stream. |
| `hash` | `...: any` | `integer` | Stable 64-bit hash of numbers/strings/booleans (for replay state checks and seeding). |

### moon.Rng

| method | params | returns | description |
|---|---|---|---|
| `:int` | `a: integer, b?: integer` | `integer` | Uniform integer in [a, b] (or [1, a] with one argument). |
| `:float` | `a?: number, b?: number` | `number` | Uniform float in [0, 1), [0, a) or [a, b). |
| `:chance` | `p: number` | `boolean` | True with probability p. |
| `:normal` | `mean?: number, sd?: number` | `number` | Normally distributed value. |
| `:pick` | `list: any[]` | `any` | Random element of a list (nil if empty). |
| `:shuffle` | `list: any[]` | `any[]` | Shuffle a list in place and return it. |
| `:weighted` | `weights: table<any, number>` | `any` | Pick a key with probability proportional to its weight. |
| `:state` | `` | `string` | Serialized state (hex) for saves. |
| `:set_state` | `s: string` | `` | Restore a state from `state()`. |
| `:clone` | `` | `moon.Rng` | Independent copy with the same state. |

## moon.physics

| function | params | returns | description |
|---|---|---|---|
| `world` | `opts?: {cell_size?: number}` | `moon.World` | Create a collision world (spatial hash cell size default 64). |
| `overlap` | `ax: number, ay: number, aw: number, ah: number, bx: number, by: number, bw: number, bh: number` | `boolean` | Rectangle overlap test. |

### moon.World

| method | params | returns | description |
|---|---|---|---|
| `:add` | `x: number, y: number, w: number, h: number, opts?: {kind?: 'solid'\|'actor'\|'trigger', layer?: integer, mask?: integer, oneway?: boolean, data?: any}` | `integer` | Add a body; returns its id. `layer` is a bit set; the body collides with others whose layer intersects its `mask`. |
| `:remove` | `id: integer` | `` | Remove a body. |
| `:has` | `id: integer` | `boolean` | The id refers to a live body. |
| `:rect` | `id: integer` | `number, number, number, number` | x, y, w, h of a body. |
| `:set_rect` | `id: integer, x: number, y: number, w?: number, h?: number` | `` | Teleport/resize without collision. |
| `:data` | `id: integer` | `any` | User data attached with opts.data. |
| `:set_data` | `id: integer, data: any` | `` | Attach user data to a body. |
| `:kind` | `id: integer` | `'solid'\|'actor'\|'trigger'` | Body kind. |
| `:move` | `id: integer, dx: number, dy: number, ignore_oneway?: boolean` | `number, number, table?` | Move with collision. Returns the new x, y and, if anything was touched, a list of hits {id, data, nx, ny, kind, tile, tx, ty, value} (id = 0 for tiles). ignore_oneway drops through one-way platforms. |
| `:free` | `x: number, y: number, w: number, h: number, mask?: integer, ignore?: integer` | `boolean` | No solid body (except `ignore`) or solid tile overlaps the rectangle. |
| `:grounded` | `id: integer` | `boolean` | Standing on something solid (checks 0.5px below). |
| `:query` | `x: number, y: number, w: number, h: number, mask?: integer` | `integer[]` | Ids of bodies overlapping a rectangle. |
| `:query_point` | `x: number, y: number, mask?: integer` | `integer[]` | Ids of bodies containing a point. |
| `:overlaps` | `id: integer` | `integer[]` | Ids of bodies (any kind) overlapping this one. |
| `:raycast` | `x1: number, y1: number, x2: number, y2: number, mask?: integer` | `{id: integer, x: number, y: number, nx: number, ny: number, dist: number, tile: boolean}?` | First solid body or tile hit by the segment. |
| `:set_tiles` | `cols: integer, rows: integer, tile_w: number, tile_h: number, cells: integer[], opts?: {x?: number, y?: number, solid?: integer[], oneway?: integer[], layer?: integer}` | `` | Collision grid (row-major). By default every non-zero cell is solid. |
| `:set_tile` | `cx: integer, cy: integer, value: integer` | `` | Change one cell (0-based cell coordinates). |
| `:tile_at` | `x: number, y: number` | `integer, integer, integer` | Cell value at a world position, and its cell coordinates. |
| `:count` | `` | `integer` | Number of live bodies. |
| `:debug_draw` | `` | `` | Outline bodies and solid tiles (solid = red, actor = green, trigger = yellow). |

## moon.space

| function | params | returns | description |
|---|---|---|---|
| `new` | `opts?: {cell?: number, chunk?: number, radius?: integer}` | `moon.Space` | Create a spatial index: query buckets of `cell` pixels (default 128), activity chunks of `chunk` pixels (default 512) and an active radius in chunks (default 2). |

### moon.Space

| method | params | returns | description |
|---|---|---|---|
| `:add` | `e: table` | `` | Index an entity table (reads id, x, y, always_active, anchor, draw_always, slept). Adding an id again updates it. |
| `:update` | `e: table` | `` | Re-read an entity's position (and flags) after a teleport. |
| `:remove` | `id: integer` | `boolean` | Forget an entity; false when it was not indexed. |
| `:has` | `id: integer` | `boolean` | The id is indexed. |
| `:sync` | `list: table, n?: integer` | `` | Re-read the positions of entities list[1..n] (default #list) in one call. |
| `:step` | `active: table, woke: table, slept: table` | `integer, integer, integer` | Decide which entities are awake. Fills `active` with the awake entities (by id), `woke` with those that just woke and `slept` with those that just fell asleep; returns the three counts. Entries past each count are set to nil. |
| `:rect` | `x: number, y: number, w: number, h: number, out: table, always?: boolean` | `integer` | Entities whose position is inside the rectangle, by id, into `out` (rest cleared); always = true also includes draw_always entities. Returns the count. |
| `:circle` | `x: number, y: number, r: number, out: table` | `integer` | Entities within distance r, nearest first (ties by id), into `out`. Returns the count. |
| `:set_points` | `points: number[]` | `` | Extra anchor positions {x1, y1, x2, y2, ...} (cameras). Takes effect at the next step. |
| `:is_active` | `x: number, y: number` | `boolean` | Whether the chunk containing this position was awake at the last step. |
| `:chunk_of` | `x: number, y: number` | `integer, integer` | Chunk coordinates of a position. |
| `:active_chunks` | `` | `integer[]` | Awake chunks as {cx1, cy1, cx2, cy2, ...} (empty when there are no anchors, meaning everything is awake). |
| `:pos` | `id: integer` | `number?, number?` | Indexed position of an entity. |
| `:count` | `` | `integer` | Number of indexed entities. |
| `:clear` | `` | `` | Forget every entity. |
| `:config` | `` | `number, number, integer` | cell size, chunk size, active radius (chunks). |
| `:signature` | `` | `integer` | Hash of the anchor chunks of the last step: changes exactly when the set of awake chunks changes. |

## moon.props

| function | params | returns | description |
|---|---|---|---|
| `new` | `opts?: {chunk?: number}` | `moon.Props` | Create a prop store with chunks of `chunk` pixels (default 512; use the world's chunk size). |

### moon.Props

| method | params | returns | description |
|---|---|---|---|
| `:kind` | `kind: integer, def: {image?: moon.Image, frames?: {x: number, y: number, w: number, h: number, ox?: number, oy?: number}[], variants?: integer, color?: color, scale?: number, body?: {w: number, h: number, ox?: number, oy?: number, layer?: integer}, hp?: integer}` | `` | Define a prop kind (0..4095). Frames are stage-major: frame = stage * variants + variant (wrapping). Default origin: bottom center. `body` makes the prop solid (registered while its chunk is active). |
| `:add` | `kind: integer, x: number, y: number, opts?: {variant?: integer, stage?: integer, hp?: integer, data?: integer, due?: integer}` | `integer` | Place a prop with its feet at (x, y); returns its id. |
| `:remove` | `id: integer` | `boolean` | Remove a prop; false when the id is stale. |
| `:has` | `id: integer` | `boolean` | The id refers to a live prop. |
| `:get` | `id: integer` | `{id: integer, kind: integer, x: number, y: number, variant: integer, stage: integer, hp: integer, data: integer, due: integer}?` | A prop's fields, or nil when the id is stale. |
| `:set` | `id: integer, fields: {x?: number, y?: number, variant?: integer, stage?: integer, hp?: integer, data?: integer, due?: integer, kind?: integer}` | `` | Change a prop. `due` (a tick, 0 = none) schedules it for take_due. |
| `:hit` | `id: integer, amount: integer` | `integer` | Subtract hp (not below 0); returns what is left (-1 for a stale id). |
| `:at` | `x: number, y: number, r: number, kind?: integer` | `integer[]` | Ids of props within r, nearest first (ties by id). |
| `:rect` | `x: number, y: number, w: number, h: number, kind?: integer` | `integer[]` | Ids of props whose feet are inside the rectangle, by id. |
| `:count` | `kind?: integer` | `integer` | Live props (of one kind). |
| `:bind` | `world: moon.World` | `` | Use this physics world for solid props (bodies are added by activate). |
| `:activate` | `chunks: integer[]` | `` | Exactly these chunks {cx1, cy1, ...} have physics bodies for their solid props (pass world.space:active_chunks()). |
| `:activate_all` | `` | `` | Give every solid prop a physics body (worlds without chunks). |
| `:remap` | `map: table<integer, integer>` | `` | Change kind numbers of existing props (old -> new), e.g. after loading a save made with a different kind list. |
| `:from_body` | `body: integer` | `integer?` | The prop owning a physics body id (from a move hit). |
| `:take_due` | `tick: integer` | `integer[]` | Props whose due tick is <= tick, earliest first; their due is reset to 0. |
| `:begin_draw` | `x: number, y: number, w: number, h: number` | `integer` | Collect the props inside a view rectangle, sorted by y then id, for draw_until/draw_rest. Returns how many. |
| `:draw_until` | `y: number` | `` | Draw collected props with y <= the given y (interleave with entities sorted by y). |
| `:draw_rest` | `` | `` | Draw the remaining collected props. |
| `:drawn` | `` | `integer` | Props drawn since the last begin_draw. |
| `:save` | `` | `string` | All props as compact bytes (positions, state, timers; not kinds). |
| `:load` | `bytes: string` | `` | Replace all props with saved bytes (kinds must be defined already). |
| `:hash` | `` | `integer` | Stable hash of every prop (same on every platform). |
| `:clear` | `` | `` | Remove every prop. |
| `:chunk_of` | `x: number, y: number` | `integer, integer` | Chunk coordinates of a position. |

## moon.terrain

| function | params | returns | description |
|---|---|---|---|
| `new` | `opts: {cols: integer, rows: integer, tile?: number, chunk?: integer, layers?: integer, x?: number, y?: number}` | `moon.Terrain` | Create a terrain of cols x rows cells of `tile` pixels (default 32), drawn in chunks of `chunk` cells (default 16), with `layers` layers of values (default 1, at most 8), placed at (x, y). |

### moon.Terrain

| method | params | returns | description |
|---|---|---|---|
| `:type` | `value: integer, def: {image: moon.Image, base?: {x: number, y: number, w?: number, h?: number}[], edges?: {x: number, y: number}\|{x: number, y: number, w?: number, h?: number}[], corners?: {x: number, y: number}\|{x: number, y: number, w?: number, h?: number}[], priority?: integer, color?: color, frame?: integer}` | `` | Give a cell value a look. base: variants (picked per cell). edges/corners: 16 frames indexed by mask (list of 16, entry 1 = mask 0 unused), or {x, y} = a 4x4 grid of `frame`-sized tiles at that origin (row-major by mask). `frame` = source tile size (default: the terrain tile size). Higher priority types draw over lower ones. |
| `:get` | `cx: integer, cy: integer, layer?: integer` | `integer` | Cell value (0 outside). |
| `:set` | `cx: integer, cy: integer, value: integer, layer?: integer` | `` | Change a cell (collision, pathing and drawing follow). |
| `:fill` | `cx: integer, cy: integer, w: integer, h: integer, value: integer, layer?: integer` | `` | Set a rectangle of cells. |
| `:load` | `cells: integer[], layer?: integer` | `` | Set every cell of a layer from a row-major list (cols*rows values). |
| `:cells` | `layer?: integer` | `integer[]` | Every cell of a layer, row-major. |
| `:at` | `x: number, y: number, layer?: integer` | `integer, integer, integer` | Cell value at a world position, and its cell coordinates. |
| `:cell_at` | `x: number, y: number` | `integer, integer` | Cell coordinates of a world position. |
| `:size` | `` | `integer, integer` | Columns and rows. |
| `:tile_size` | `` | `number` | Cell size in pixels. |
| `:pixel_size` | `` | `number, number` | Width and height in pixels. |
| `:collide` | `world: moon.World, opts?: {solid?: integer[], oneway?: integer[], layer?: integer, physics_layer?: integer}` | `` | Drive the physics world's tile grid from a layer (solid values; default: every non-zero value). |
| `:pathing` | `grid: moon.Grid, opts?: {costs?: table<integer, number>, default?: number, layer?: integer}` | `` | Drive a path grid of the same size: cost per cell value (0 = wall; values not listed cost `default`, 1). |
| `:draw` | `x: number, y: number, w: number, h: number` | `integer` | Draw layer 1 where it overlaps the rectangle (the camera view); returns the number of tiles drawn. |
| `:drawn` | `` | `integer` | Tiles drawn by the last draw. |
| `:count` | `value: integer, layer?: integer` | `integer` | How many cells have this value. |
| `:rgba` | `palette: table<integer, color>, layer?: integer` | `string` | One RGBA pixel per cell (cols*rows*4 bytes) from a value -> color table (missing: transparent): a minimap via gfx.new_image. |
| `:save` | `` | `string` | Every layer as compact bytes. |
| `:restore` | `bytes: string` | `` | Load bytes from save (same size and layer count). |
| `:hash` | `` | `integer` | Stable hash of every layer. |

## moon.gen

| function | params | returns | description |
|---|---|---|---|
| `noise_grid` | `cols: integer, rows: integer, opts?: {seed?: integer, scale?: number, octaves?: integer, lacunarity?: number, gain?: number, island?: number}` | `number[]` | Fractal Perlin noise per cell, about -1..1 (scale = cells per noise unit, default 32). island > 0 subtracts a radial falloff (distance from the centre, 0 at the centre and `island` at the edge) so the map becomes an island. |
| `poisson` | `w: number, h: number, r: number, opts?: {seed?: integer, x?: number, y?: number, k?: integer, max?: integer}` | `number[]` | Poisson-disc points at least r apart inside the rectangle, as {x1, y1, x2, y2, ...} in generation order. k = tries per point (default 20), max = point cap. |
| `voronoi` | `cols: integer, rows: integer, seeds: number[], mask?: integer[]` | `integer[]` | For every cell, the 1-based index of the nearest seed {cx1, cy1, ...} (squared distance, ties to the lower index); cells where mask is 0 get 0. |
| `distance` | `cols: integer, rows: integer, cells: integer[], value: integer, opts?: {diagonal?: boolean, max?: integer}` | `integer[]` | Steps from every cell to the nearest cell equal to `value` (0 on them; -1 when unreachable or beyond max). |
| `regions` | `cols: integer, rows: integer, cells: integer[], opts?: {diagonal?: boolean}` | `integer[], integer[]` | Connected areas of equal value: a 1-based label per cell, and the size of each label. |

## moon.tilemap

| function | params | returns | description |
|---|---|---|---|
| `load` | `path: string, level?: string\|integer` | `moon.Map` | Load an LDtk level (by identifier or 1-based index; default first) or a Tiled JSON map (embedded tilesets, CSV layers). |
| `levels` | `path: string` | `{name: string, x: number, y: number, w: number, h: number}[]` | Levels of an LDtk project with their world rectangles. |

### moon.Map

| method | params | returns | description |
|---|---|---|---|
| `:draw` | `layer?: string, view?: {x: number, y: number, w: number, h: number}` | `` | Draw all visible tile layers (or one by name), bottom to top. `view` (map coordinates) skips off-screen tiles. |
| `:size` | `` | `number, number` | Map size in pixels. |
| `:tile_size` | `` | `number, number` | Grid size in pixels. |
| `:name` | `` | `string` | Level identifier (LDtk) or file name (Tiled). |
| `:world_pos` | `` | `number, number` | Level position in the LDtk world. |
| `:layers` | `` | `{name: string, kind: string, cols: integer, rows: integer, grid: number, visible: boolean}[]` | Layers bottom to top. |
| `:grid` | `layer: string` | `integer[], integer, integer, number, number, number` | Cell values (row-major), cols, rows, cell size, offset x, offset y — pass to world:set_tiles. |
| `:value` | `layer: string, cx: integer, cy: integer` | `integer` | Cell value (IntGrid value or tile id+1; 0 = empty). |
| `:entities` | `layer?: string` | `table[]` | Entities/objects: {name, x, y, w, h, layer, id, fields}. Fields are LDtk field instances or Tiled properties by name. |
| `:properties` | `` | `table` | Level fields (LDtk) or map properties (Tiled) by name. |
| `:set_visible` | `layer: string, visible: boolean` | `` | Show or hide a layer in draw(). |
| `:background` | `` | `integer?` | Background color if the map defines one. |

## moon.path

| function | params | returns | description |
|---|---|---|---|
| `grid` | `cols: integer, rows: integer, opts?: {topology?: 'square4'\|'square8'\|'hex_odd_r'\|'hex_odd_q', corner_cut?: boolean, cost?: number}` | `moon.Grid` | Pathfinding grid (all cells cost 1 unless opts.cost). |

### moon.Grid

| method | params | returns | description |
|---|---|---|---|
| `:size` | `` | `integer, integer` | Columns and rows. |
| `:set` | `x: integer, y: integer, cost: number` | `` | Cost to enter a cell (0 = wall, 1 = normal, 3 = swamp...). |
| `:get` | `x: integer, y: integer` | `number` | Cost of a cell (0 outside the grid). |
| `:fill` | `cost: number` | `` | Set every cell. |
| `:load` | `cells: integer[], costs?: table<integer, number>` | `` | Set costs from cell values (e.g. map:grid()). Default: 0 -> 1, anything else -> wall; `costs` maps value -> cost. |
| `:passable` | `x: integer, y: integer` | `boolean` | Inside the grid and not a wall. |
| `:find` | `sx: integer, sy: integer, tx: integer, ty: integer, max_cost?: number` | `{x: integer, y: integer}[]?, number?` | A* path (start excluded, goal included) and its cost, or nil. |
| `:flow` | `targets: {x: integer, y: integer}[], max_cost?: number` | `moon.Flow` | Flow field toward the nearest target: every unit asks :dir(x, y). |
| `:reachable` | `sx: integer, sy: integer, budget: number` | `{x: integer, y: integer, cost: number}[]` | Cells reachable within a movement budget (tactics move range), start excluded. |
| `:line_of_sight` | `x1: integer, y1: integer, x2: integer, y2: integer` | `boolean` | No wall cell strictly between the two cells. |
| `:neighbors` | `x: integer, y: integer` | `{x: integer, y: integer}[]` | Passable neighbors (respects topology). |
| `:distance` | `x1: integer, y1: integer, x2: integer, y2: integer` | `number` | Grid distance ignoring walls (Manhattan / octile / hex). |
| `:block` | `x: integer, y: integer, on?: boolean` | `` | Mark a cell blocked by something that moves (a unit, a crate) on top of its static cost; on = false unblocks. Static costs stay untouched. |
| `:blocked` | `x: integer, y: integer` | `boolean` | A dynamic blocker sits on the cell. |
| `:clear_blocks` | `` | `` | Remove every dynamic blocker (e.g. before marking this turn's units). |

### moon.Flow

| method | params | returns | description |
|---|---|---|---|
| `:dir` | `x: integer, y: integer` | `integer, integer` | Step direction (dx, dy) toward the nearest target; 0, 0 at a target or when unreachable. |
| `:next` | `x: integer, y: integer` | `integer?, integer?` | Next cell toward the nearest target, or nil. |
| `:dist` | `x: integer, y: integer` | `number?` | Cost to the nearest target, nil if unreachable. |

## moon.fx

| function | params | returns | description |
|---|---|---|---|
| `particles` | `def?: {max?: integer, rate?: number, life?: number[], speed?: number[], angle?: number, spread?: number, gravity?: number[], damping?: number, size?: number[], spin?: number[], area?: number[], colors?: color[], color?: color, shape?: 'circle'\|'rect'\|'image', image?: moon.Image, quad?: number[], blend?: 'alpha'\|'add', rotate_to_velocity?: boolean, seed?: integer}` | `moon.Emitter` | Particle emitter. Ranges are {min, max}; size is {start, end}; colors is a gradient over each particle's life. |
| `lights` | `opts?: {ambient?: color}` | `moon.Lights` | 2D light layer: additive point lights, hard shadows from occluder rectangles, multiplied over the scene. |

### moon.Emitter

| method | params | returns | description |
|---|---|---|---|
| `:emit` | `n: integer, x?: number, y?: number, angle?: number, spread?: number` | `` | Spawn a burst of n particles (at the emitter position by default); angle/spread override the emitter's direction for this burst only. |
| `:update` | `dt: number` | `` | Advance the simulation (spawns continuously while started). |
| `:draw` | `` | `` | Draw particles (tinted by the current color). |
| `:move_to` | `x: number, y: number` | `` | Move the emitter (new particles spawn here). |
| `:start` | `rate?: number` | `` | Emit continuously at `rate` particles per second. |
| `:stop` | `` | `` | Stop continuous emission (live particles finish). |
| `:count` | `` | `integer` | Live particles. |
| `:clear` | `` | `` | Remove all particles. |
| `:set` | `def: table` | `` | Replace the parameters (same fields as moon.fx.particles). |
| `:running` | `` | `boolean` | Emitting continuously. |

### moon.Lights

| method | params | returns | description |
|---|---|---|---|
| `:add` | `light: {x: number, y: number, radius?: number, color?: color, intensity?: number}` | `integer` | Add a point light; returns its id. |
| `:set` | `id: integer, fields: {x?: number, y?: number, radius?: number, color?: color, intensity?: number, on?: boolean}` | `` | Update a light. |
| `:remove` | `id: integer` | `` | Remove a light. |
| `:clear` | `` | `` | Remove all lights. |
| `:occluder` | `x: number, y: number, w: number, h: number` | `` | Add a rectangle that casts shadows (cleared with clear_occluders). |
| `:clear_occluders` | `` | `` | Remove all occluders added with occluder() (re-add moving ones every frame). Static occluders stay. |
| `:add_occluder` | `x: number, y: number, w: number, h: number` | `integer` | Add a static occluder (walls, trees): kept until removed, and only the lights near it look at it. Returns its id. |
| `:remove_occluder` | `id: integer` | `` | Remove a static occluder. |
| `:clear_static` | `` | `` | Remove every static occluder. |
| `:occluder_count` | `` | `integer, integer` | Per-frame and static occluders. |
| `:set_ambient` | `c: color` | `` | Darkness color where no light reaches. |
| `:draw` | `ox?: number, oy?: number, zoom?: number` | `` | Multiply the lighting over the current target. World point (x, y) maps to (x*zoom + ox, y*zoom + oy) — pass the camera's view (call outside the camera transform). |

## moon.pack

| function | params | returns | description |
|---|---|---|---|
| `encode` | `value: any, opts?: {skip?: boolean}` | `string` | Encode a value as deterministic MessagePack bytes (map keys sorted, floats kept apart from integers). `skip` drops functions/userdata instead of raising. |
| `decode` | `bytes: string` | `any` | Decode bytes from `encode` (any MessagePack without extension types). Raises on malformed input. |
| `hash` | `value: any, opts?: {skip?: boolean}` | `integer` | Stable 64-bit hash of a value's encoding (same on every run and target). |
| `equal` | `a: any, b: any` | `boolean` | Deep equality of plain data: tables compared by content, 1 and 1.0 are different. |
| `copy` | `value: any` | `any` | Deep copy of a table (metatables are kept, nested tables copied). Other values are returned as is. |
| `diff` | `old: table, new: table` | `table?` | Changes that turn `old` into `new`: {set = {k = v}, del = {k...}, sub = {k = nested diff}}, or nil when equal. Values in `set` are shared with `new`. |
| `patch` | `target: table, diff: table` | `table` | Apply a diff from `diff` to `target` in place (set values are copied) and return it. |
| `base64` | `bytes: string` | `string` | Standard base64 (with padding): binary data inside JSON saves and text protocols. |
| `unbase64` | `text: string` | `string` | Decode standard base64. Raises on malformed input. |
| `deflate` | `bytes: string, level?: integer` | `string` | Compress bytes as a raw deflate stream (RFC 1951; level 1 fastest .. 9 smallest, default 6). Saves and big payloads; network messages are compressed natively (moon.net.configure compress). |
| `inflate` | `bytes: string, max?: integer` | `string` | Decompress a raw deflate stream. Raises on malformed input or when the result would exceed `max` bytes (default 256 MB). |

## moon.replica

| function | params | returns | description |
|---|---|---|---|
| `new` | `opts?: {sleep?: integer, rescan?: integer}` | `moon.Replica` | Snapshot encoder for a room. sleep = frames without a change after which an entity is re-read only every `rescan` frames (default 0 = always read; rescan default 4). |

### moon.Replica

| method | params | returns | description |
|---|---|---|---|
| `:frame` | `` | `integer` | Start a send frame; returns its number (1, 2, ...). Put every synced entity, then call finish. |
| `:put` | `e: table, fields: string[], always?: boolean, priority?: number` | `` | Read and encode the entity's fields (reads id, prefab once, x/y for the area of interest). Pass the same `fields` table for every entity of a kind and do not change it. always = in every view; priority = weight under a byte budget (default 1). |
| `:finish` | `` | `integer` | End the frame: entities not put since frame() are gone. Returns the number of entities. |
| `:vanish` | `id: integer` | `boolean` | The entity is leaving without being destroyed (a stashed player): views list it under `out`, not `gone`. Call before it stops being put. |
| `:touch` | `id: integer` | `boolean` | Re-read a sleeping entity at its next put (after a change made while it slept). |
| `:view` | `opts?: {acked?: boolean, budget?: integer}` | `moon.ReplicaView` | A client's view. acked = the baseline is what the client acknowledged (unreliable transports), else what was sent; budget = bytes of entities per snapshot (0 = no limit). |
| `:has` | `id: integer` | `boolean` | The entity was put in the current frame (or the last finished one). |
| `:count` | `` | `integer` | Number of live entities. |
| `:stats` | `` | `{entities: integer, frame: integer, reads: integer, asleep: integer, layouts: integer}` | Entities, frame number, fields read and entities skipped as asleep in the current frame, field lists. |

### moon.ReplicaView

| method | params | returns | description |
|---|---|---|---|
| `:focus` | `x?: number, y?: number, r?: number, margin?: number` | `` | Area of interest: a circle (an entity the client knows stays until it is `margin` beyond it, default r/8). No arguments: everything. |
| `:area` | `x0: number, y0: number, x1: number, y1: number, margin?: number` | `` | Area of interest: a rectangle (corners), with a margin for known entities (default 0). |
| `:own` | `id?: integer` | `` | The client's own entity: always in view and first under a budget. |
| `:set_budget` | `bytes: integer` | `` | Bytes of entities per snapshot (0 = no limit). The own entity always goes. |
| `:snapshot` | `header?: table, force?: boolean` | `string?` | The snapshot for this client as MessagePack bytes (send with moon.net.send_packed): header's entries plus ents / gone / out / seq / full. nil when nothing changed (unless force). |
| `:ack` | `seq: integer` | `boolean` | Acked views: the client received the snapshot with this seq. false when it is unknown or too old (64 snapshots). |
| `:reset` | `` | `` | Forget what the client has: the next snapshot is full (a reconnect). |
| `:knows` | `id: integer` | `boolean` | The client has this entity (acked views: acknowledged). |
| `:stats` | `` | `{known: integer, pending: integer, bytes: integer, ents: integer}` | Entities the client has, changed entities waiting for budget, size and entity count of the last snapshot. |

## moon.http

| function | params | returns | description |
|---|---|---|---|
| `request` | `opts: {url: string, method?: string, headers?: table<string, string>, body?: string, json?: any, decode?: 'json'}, callback?: fun(res: {ok: boolean, status: integer, body: string, data?: any, error?: string, id: integer})` | `integer` | Start a request; `callback(res)` runs at the start of a later tick. `json` sends a value as a JSON body; `decode = 'json'` fills res.data. Returns the request id. |
| `get` | `url: string, callback?: fun(res: table)` | `integer` | GET request (see request). |
| `post` | `url: string, body: string\|table, callback?: fun(res: table)` | `integer` | POST a string, or a table as JSON (see request). |
| `pending` | `` | `integer` | Requests (and other background jobs) not delivered yet. |

## moon.net

| function | params | returns | description |
|---|---|---|---|
| `connect` | `url: string, opts?: {latency?: number, jitter?: number}` | `integer` | Open a WebSocket connection (ws:// or wss:// on the web); an 'open' or 'close' event follows. Returns the connection id. |
| `listen` | `port: integer, opts?: {host?: string}` | `boolean, string?` | Server: accept WebSocket peers (path /ws) on a port; their events arrive in this VM's inbox. Desktop only. |
| `loopback` | `` | `integer, integer` | Two connected ends inside this process (client, server): listen-server games and tests. |
| `send` | `conn: integer, value: any, opts?: {unreliable?: boolean}` | `boolean` | Send a value (moon.pack encoded). Unreliable sends may be dropped by the network simulator. |
| `close` | `conn: integer` | `` | Close a connection (a 'close' event reaches the other side). |
| `poll` | `` | `{type: 'open'\|'message'\|'close'\|'room'\|'http'\|'returned', conn: integer, data?: any, reason?: string, from?: integer}[]` | Events delivered to this VM since the last poll (in arrival order). 'returned': a room ended with this connection in it and handed it back to the main VM. |
| `sim` | `conn: integer?, opts: {latency?: number, jitter?: number, loss?: number}` | `` | Network simulation (milliseconds; loss 0..1 of unreliable messages) for one connection's incoming events, or the default for new ones with nil. |
| `stats` | `conn: integer` | `{bytes_in: integer, bytes_out: integer, wire_in: integer, wire_out: integer, msgs_in: integer, msgs_out: integer, idle: number, open: boolean}?` | Traffic counters of a connection: bytes_* count message bytes before compression, wire_* as they travel (wire_out grows when the writer thread sends); idle = seconds since anything arrived on a WebSocket (0 for loopback and browser connections). |
| `assign` | `conn: integer, room: integer` | `boolean` | Server: route a connection's future events to a room VM (0 = back to the main VM). |
| `room_start` | `kind: string, args?: any` | `integer` | Server: run server/rooms/<kind>.lua in a new Lua VM on its own thread. Returns the room id. |
| `room_send` | `room: integer, value: any` | `boolean` | Main VM to room: a 'room' event with the value. |
| `room_stop` | `room: integer` | `` | Stop a room VM (its thread ends after the current tick). |
| `room_id` | `` | `integer` | This VM's room id (0 in the main VM). |
| `lobby_send` | `value: any` | `boolean` | Room to main VM: a 'room' event with `from` = this room's id. |
| `now` | `` | `number` | Monotonic time in seconds (for round-trip measurements). |
| `http_serve` | `on: boolean` | `` | Server: hand plain HTTP requests on the listening port to this VM as 'http' events (moon.server does this for server/routes). |
| `respond` | `request: integer, status: integer, body?: string, headers?: table<string, string>` | `boolean` | Answer an 'http' event (its conn is the request id). |
| `static` | `prefix: string, dir: string` | `` | Server: serve files under a URL prefix from a directory on disk, natively (e.g. '/play/' -> the web build). index.html for directories. |
| `send_packed` | `conn: integer, bytes: string, opts?: {unreliable?: boolean}` | `boolean` | Send bytes that already are a moon.pack value (moon.pack.encode): encode once, send to many. |
| `pending` | `conn: integer` | `integer` | Bytes queued for the connection and not written to its socket yet (a slow peer's backlog). |
| `transport` | `conn: integer` | `'ws'\|'web'\|'loopback'?` | How the connection travels: desktop WebSocket, browser WebSocket, or in-process loopback. |
| `configure` | `conn: integer?, opts: {max_message?: integer, max_queue?: integer, ping?: number, timeout?: number, compress?: boolean}` | `` | Limits of one connection, or the defaults for new ones with nil: largest incoming message (bytes, server peers; default 1 MB), send backlog before a slow peer is dropped (default 8 MB), seconds idle before a ping (10), seconds silent before the connection closes (30; 0 = never), and whether messages of 1 KB and more are deflated (default off: turn it on only when the other side runs moon2d, which inflates them; moon.netplay does after hello/welcome). |
| `owner` | `conn: integer` | `integer?` | The VM that receives the connection's events (0 = main VM, else a room id). |
| `requeue` | `conn: integer, events: {type: 'open'\|'message'\|'close', data?: any, reason?: string}[]` | `` | Hand events this VM polled but did not handle to the connection's current owner, ahead of what arrived since (moon.netplay.pump does this when a connection moves mid-batch). |

## moon.db

| function | params | returns | description |
|---|---|---|---|
| `open` | `path: string` | `moon.Db` | Open (or create) an SQLite database. Relative paths are inside the save directory; ':memory:' is a private in-memory database. WAL mode, foreign keys on. |
| `available` | `` | `boolean` | Whether this build has SQLite (desktop and server builds do, the web build does not). |

### moon.Db

| method | params | returns | description |
|---|---|---|---|
| `:exec` | `sql: string, params?: table` | `integer, integer` | Run a statement; returns rows changed and the last inserted rowid. Without params the text may hold several statements. |
| `:query` | `sql: string, params?: table` | `table[]` | All result rows, each a table keyed by column name. |
| `:one` | `sql: string, params?: table` | `table?` | The first result row, or nil. |
| `:value` | `sql: string, params?: table` | `any` | The first column of the first row, or nil. |
| `:transaction` | `fn: function` | `any` | Run fn inside BEGIN/COMMIT; an error rolls back and is raised again. Returns fn's first result. |
| `:close` | `` | `` | Close the database (also happens when it is garbage collected). |

## moon.crypto

| function | params | returns | description |
|---|---|---|---|
| `hash_password` | `password: string` | `string` | argon2id hash in PHC format (salted; about 20 MB and a few ms per call: fine for logins, not per frame). |
| `verify_password` | `hash: string, password: string` | `boolean` | Whether the password matches a hash from hash_password. |
| `token` | `bytes?: integer` | `string` | Random hex string from the OS's secure generator (default 32 bytes = 64 hex chars). |
| `sha256` | `data: string` | `string` | SHA-256 of a string, hex. |
| `sha256_file` | `path: string` | `string?` | SHA-256 of a file on disk (absolute, or relative to the working directory), hex; nil if unreadable. |
| `hmac_sha256` | `key: string, data: string` | `string` | HMAC-SHA-256, hex (signing tokens and payloads). |
| `equal` | `a: string, b: string` | `boolean` | Constant-time string comparison (compare secrets and signatures with this). |

## moon.updater

| function | params | returns | description |
|---|---|---|---|
| `install_dir` | `` | `string?` | Directory of the running executable (nil on the web). |
| `local_sha256` | `path: string` | `string?` | SHA-256 (hex) of a file in the install directory, nil if missing. |
| `write` | `path: string, data: string, sha256: string` | `boolean, string?` | Install a file: written to path.part, verified, renamed into place (the running exe is moved to .old first). |
| `restart` | `` | `boolean` | Start the executable again with the same arguments and quit this one (after an update). |
| `cleanup` | `` | `integer` | Delete .old and .part leftovers of earlier updates; returns how many. |

## Runtime modules

Loaded on first use as `moon.<name>`. Sources (usage notes at the top of each file) live in `src/runtime/moon/` and are exported to `docs/runtime/moon/` for editor completion.

- `moon.ui`
- `moon.bt`
- `moon.kit`
- `moon.app`
- `moon.hud`
- `moon.vec`
- `moon.bgm`
- `moon.fsm`
- `moon.ecs`
- `moon.grid`
- `moon.undo`
- `moon.data`
- `moon.util`
- `moon.feel`
- `moon.boot`
- `moon.test`
- `moon.anim`
- `moon.save`
- `moon.prof`
- `moon.post`
- `moon.class`
- `moon.debug`
- `moon.level`
- `moon.event`
- `moon.tools`
- `moon.timer`
- `moon.tween`
- `moon.world`
- `moon.story`
- `moon.scene`
- `moon.prefs`
- `moon.online`
- `moon.kit.td`
- `moon.editor`
- `moon.action`
- `moon.server`
- `moon.assets`
- `moon.kit.ai`
- `moon.camera`
- `moon.locale`
- `moon.screens`
- `moon.netplay`
- `moon.luadata`
- `moon.backend`
- `moon.inspect`
- `moon.effects`
- `moon.kit.dice`
- `moon.kit.shop`
- `moon.worldgen`
- `moon.kit.loot`
- `moon.dialogue`
- `moon.cutscene`
- `moon.controls`
- `moon.kit.turns`
- `moon.kit.waves`
- `moon.kit.stats`
- `moon.kit.cards`
- `moon.kit.wallet`
- `moon.kit.ledger`
- `moon.platformer`
- `moon.kit.combat`
- `moon.kit.quests`
- `moon.kit.status`
- `moon.kit.tactics`
- `moon.kit.crafting`
- `moon.kit.progress`
- `moon.kit.abilities`
- `moon.kit.equipment`
- `moon.kit.inventory`
- `moon.kit.checkpoint`
