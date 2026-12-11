-- rex-baguette: Rex plugin for live iOS simulator streaming via Baguette + Kitty graphics.
-- Amber:  { "min/rex-baguette", opts = { keys = { stream = "alt+cmd+s", toggle_float = "alt+cmd+f" } } }
-- Direct: dofile(os.getenv("HOME") .. "/.local/share/rex-baguette/lua/rex-baguette/init.lua").setup({ ... })

local M, config, unpack = {}, {}, table.unpack or unpack
local ROOT = debug.getinfo(1, "S").source:gsub("^@", ""):match("^(.*)/lua/[^/]+/[^/]+$") or "."
local DEFAULT_CONFIG = {
  baguette_bin = nil, streamer_bin = nil, device_set = nil, device = nil,
  adaptive = true, bands = false, browser_port = 8421,
  remote = "auto", fps = 30, quality = 0.85, scale = 2, max_scale = 1.5, codec = "zlib", mouse = "auto",
  split_direction = "horizontal", split_side = "after", split_ratio = 0.68,
  float_bounds = { 0.66, 0.04, 0.32, 0.92 }, keys = nil, bindings = false,
}
local DEFAULT_BINDINGS = { stream = "alt+cmd+s", toggle_float = "alt+cmd+f", button = "alt+cmd+h", rotate = "alt+cmd+r" }
local REMOTE_PROBE = table.concat({
  'for p in "$(command -v rex-baguette-stream 2>/dev/null || true)"',
  '"$HOME/.local/share/rex-baguette/bin/rex-baguette"',
  '"$HOME/.local/share/rex/amber/plugins/rex-baguette/bin/rex-baguette"',
  '"$HOME/.local/bin/rex-baguette-stream"; do [ -n "$p" ] && [ -x "$p" ] && exec "$p" "$@"; done;',
  'echo "rex-baguette not found on host; install rex-baguette on the host Mac" >&2; exit 1',
}, " ")

local function nonempty(s) return type(s) == "string" and s ~= "" end
local function expand_home(p) return (type(p) == "string" and p:sub(1, 2) == "~/") and ((os.getenv("HOME") or "") .. p:sub(2)) or p end
local function shell_quote(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end
local function shell_quote_remote(s)
  s = tostring(s)
  if s == "~" then return '"$HOME"' end
  return s:sub(1, 2) == "~/" and ('"$HOME"' .. shell_quote(s:sub(2))) or shell_quote(s)
end
local function read_file(path)
  local f = nonempty(path) and io.open(path, "r") or nil
  if not f then return nil end
  local text = f:read("*a"); f:close()
  return text
end
local function first_existing(paths)
  for _, p in ipairs(paths) do
    local f = nonempty(p) and io.open(p, "r") or nil
    if f then f:close(); return p end
  end
end

local function find_local_baguette()
  if nonempty(config.baguette_bin) then return expand_home(config.baguette_bin) end
  local h = os.getenv("HOME") or ""
  return first_existing({ "/opt/homebrew/bin/baguette", "/usr/local/bin/baguette", h .. "/.local/bin/baguette" })
end

local function resolve_bin(key, fallback, local_candidates, is_remote)
  if is_remote then return nonempty(config[key]) and config[key] or fallback end
  if nonempty(config[key]) then return expand_home(config[key]) end
  return first_existing(local_candidates) or fallback
end

local function should_use_session_host(ctx)
  if type(config.remote) == "boolean" then return config.remote end
  if ctx and nonempty(ctx.server) and rex.servers then
    for _, label in ipairs(rex.servers() or {}) do if label == ctx.server then return true end end
  end
  return not find_local_baguette()
end

local function append_device_set(argv, is_remote)
  if nonempty(config.device_set) then
    argv[#argv + 1] = "--device-set"
    argv[#argv + 1] = is_remote and config.device_set or expand_home(config.device_set)
  end
  return argv
end

local function exec_baguette(ctx, sub_argv, opts)
  opts = opts or {}
  local is_remote = should_use_session_host(ctx)
  local h = os.getenv("HOME") or ""
  local bin = resolve_bin("baguette_bin", "baguette",
    { "/opt/homebrew/bin/baguette", "/usr/local/bin/baguette", h .. "/.local/bin/baguette" }, is_remote)
  local argv = append_device_set({ bin, unpack(sub_argv) }, is_remote)

  if not is_remote then
    local res, err = rex.exec(argv, { timeout = opts.timeout or 15, stdin = opts.stdin, stderr = false })
    return res and { ok = res.ok, code = res.code, output = res.stdout or "" } or nil, err
  end
  local quoted = {}
  for i, a in ipairs(argv) do quoted[i] = shell_quote_remote(a) end
  local env, cmd = {}, table.concat(quoted, " ") .. " 2>/dev/null"
  if opts.stdin then env.REX_BAGUETTE_STDIN = opts.stdin; cmd = 'printf %s "$REX_BAGUETTE_STDIN" | ' .. cmd end
  local res, err = rex.exec.session({ "sh", "-c", cmd }, {
    block = ctx and ctx.block_id or nil, env = env, timeout = opts.timeout or 15,
  })
  return res and { ok = res.ok, code = res.code, output = res.output or "" } or nil, err
end

-- MARK: Per-Session Binding Store & Smart 4-Tier Matching

local function session_store_path()
  local xdg = os.getenv("XDG_CACHE_HOME")
  return (nonempty(xdg) and xdg or ((os.getenv("HOME") or "/tmp") .. "/.cache")) .. "/rex-baguette/sessions.json"
end

local function load_session_store()
  local text = read_file(session_store_path())
  local decoded = nonempty(text) and rex.json.decode(text) or nil
  return type(decoded) == "table" and decoded or {}
end

local function get_session_binding(session_id)
  local entry = nonempty(session_id) and load_session_store()[session_id] or nil
  return (type(entry) == "table" and nonempty(entry.udid)) and entry or nil
end

local function save_session_binding(session_id, sim)
  if not nonempty(session_id) or not sim or not sim.udid then return end
  local path = session_store_path()
  local dir = path:match("^(.*)/[^/]+$")
  if nonempty(dir) then rex.exec({ "/bin/mkdir", "-p", dir }, { timeout = 5, stdout = false, stderr = false }) end
  local store = load_session_store()
  store[session_id] = { udid = sim.udid, name = sim.name or sim.udid:sub(1, 8) }
  local encoded = rex.json.encode(store, { indent = true })
  local f = encoded and io.open(path, "w")
  if f then f:write(encoded .. "\n"); f:close() end
end

local function list_simulators(ctx)
  local res, err = exec_baguette(ctx, { "list", "--json" }, { timeout = 15 })
  if not res then return nil, "Failed to run baguette: " .. tostring(err) end
  if not res.ok then return nil, "baguette list exited with status " .. tostring(res.code) end
  local s, e = res.output:find("{"), res.output:match(".*%}()")
  local json_text = s and (e and res.output:sub(s, e - 1) or res.output:sub(s)) or res.output
  local decoded, derr = rex.json.decode(json_text)
  if not decoded then return nil, "Failed to decode baguette list JSON: " .. tostring(derr) end

  local running, available, by_udid, all = decoded.running or {}, decoded.available or {}, {}, {}
  for _, pair in ipairs({ { running, true }, { available, false } }) do
    for _, sim in ipairs(pair[1]) do
      if sim.udid and not by_udid[sim.udid] then
        sim._booted = pair[2] or (sim.state == "Booted")
        by_udid[sim.udid], all[#all + 1] = sim, sim
      end
    end
  end
  return { running = running, available = available, all = all, by_udid = by_udid }, nil
end

local function match_simulator(data, query, exact_only)
  if not data or not nonempty(query) then return nil end
  if data.by_udid[query] then return data.by_udid[query] end
  local q = query:lower()
  local passes = {
    function(s) return s.udid and s.udid:lower() == q end,
    function(s) return s.name and s.name:lower() == q end,
  }
  if not exact_only then
    passes[3] = function(s) return s.udid and s.udid:lower():sub(1, #q) == q end
    passes[4] = function(s) return s.name and s.name:lower():find(q, 1, true) ~= nil end
  end
  for _, pred in ipairs(passes) do
    for _, s in ipairs(data.all) do if pred(s) then return s end end
  end
end

local function read_project_config(pwd)
  if not nonempty(pwd) then return nil end
  local dir = pwd:gsub("/+$", "")
  for _ = 1, 5 do
    if dir == "" then break end
    local text = read_file(dir .. "/.rex-baguette.json")
    local obj = text and rex.json.decode(text) or nil
    if type(obj) == "table" then return obj end
    local parent = dir:match("^(.*)/[^/]+$")
    if not parent or parent == dir then break end
    dir = parent
  end
end

local function matches_filter(sim, filter)
  return (filter == "running" and sim._booted == true) or (filter == "shutdown" and not sim._booted) or filter == "all"
end

-- Must be called directly from an action's run() (never inside pcall).
local function pick_simulator_ui(ctx, data, title, filter, allow_fallback)
  local bound, items = get_session_binding(ctx and ctx.session_id or nil), {}
  for _, sim in ipairs(data.all) do
    if sim.udid and matches_filter(sim, filter) then
      items[#items + 1] = {
        id = sim.udid,
        title = (sim.name or sim.udid) .. ((bound and bound.udid == sim.udid) and " (session)" or ""),
        subtitle = (sim.runtime or "iOS") .. " · " .. sim.udid:sub(1, 8),
        icon = sim._booted and "star" or "terminal",
        detail = sim._booted and "Booted" or (sim.state or "Shutdown"),
      }
    end
  end
  if #items == 0 then rex.log("warn", "rex-baguette: no matching simulators found"); return nil, "no matching simulators found" end

  local udid, why = nil, "unsupported"
  if rex.ui and rex.ui.pick then
    udid, why = rex.ui.pick{ title = title, placeholder = "Filter simulators by name or runtime…", items = items }
  end
  if udid then return data.by_udid[udid], nil end
  if why ~= "cancelled" and why ~= "timeout" then
    if allow_fallback then
      local bound_sim = bound and data.by_udid[bound.udid]
      if bound_sim and matches_filter(bound_sim, filter) then return bound_sim, nil end
      if filter ~= "shutdown" and data.running[1] then return data.running[1], nil end
    end
    rex.log("warn", "rex-baguette: simulator picker unavailable (" .. tostring(why) .. "); pass udid=... or device=... instead")
  end
  return nil, why
end

local function resolve_session_simulator(ctx, args, opts)
  args, opts = args or {}, opts or {}
  local filter, session_id = opts.filter or "all", ctx and ctx.session_id or nil
  local data, err = list_simulators(ctx)
  if not data then rex.log("warn", "rex-baguette: " .. tostring(err)); return nil, err end
  local function remember(sim)
    if opts.save ~= false then save_session_binding(session_id, sim) end
    return sim, nil
  end

  local explicit = (nonempty(args.udid) and args.udid) or (nonempty(args.device) and args.device) or nil
  if explicit then
    local matched = match_simulator(data, explicit, false)
    if matched then return remember(matched) end
    if nonempty(args.udid) then return { udid = args.udid, name = args.udid:sub(1, 8), _booted = true }, nil end
    return nil, "no simulator matching: " .. tostring(explicit)
  end

  if not (opts.force_pick == true or args.pick == true) then
    local bound = get_session_binding(session_id)
    local bound_sim = bound and data.by_udid[bound.udid]
    if bound_sim and matches_filter(bound_sim, filter) then return bound_sim, nil end

    local pwd_res = (ctx and ctx.block_id) and rex.block.call("com.superlogical.terminal", "pwd", { block_id = ctx.block_id }) or nil
    local pwd = (type(pwd_res) == "table" and nonempty(pwd_res.pwd)) and pwd_res.pwd or nil
    local view = rex.session.view{ session_id = session_id }
    local label = type(view) == "table" and ((nonempty(view.label) and view.label)
      or (type(view.session) == "table" and nonempty(view.session.label) and view.session.label)) or nil
    local proj = (pwd and not should_use_session_host(ctx)) and read_project_config(pwd) or nil

    for _, c in ipairs({
      { proj and (proj.udid or proj.device), false }, { label, true },
      { pwd and pwd:gsub("/+$", ""):match("([^/]+)$"), true }, { config.device, false },
    }) do
      local matched = match_simulator(data, c[1], c[2])
      if matched and matches_filter(matched, filter) then return remember(matched) end
    end
    if opts.auto_single_running and filter == "running" and #data.running == 1 then return data.running[1], nil end
  end

  local sim, pick_err = pick_simulator_ui(ctx, data, opts.title or "Select Simulator", filter, not opts.no_fallback)
  return sim and remember(sim) or nil, pick_err
end

-- MARK: Pane & Layer Helpers

local function build_stream_layout(ctx, sim, opts)
  opts = opts or {}
  local is_remote, h = should_use_session_host(ctx), os.getenv("HOME") or ""
  local streamer = resolve_bin("streamer_bin", "rex-baguette-stream", {
    ROOT .. "/bin/rex-baguette", h .. "/.local/bin/rex-baguette-stream",
    "/opt/homebrew/bin/rex-baguette-stream", "/usr/local/bin/rex-baguette-stream",
  }, is_remote)
  local cmd = {
    streamer, "--udid", sim.udid, "--name", sim.name or sim.udid:sub(1, 8),
    "--fps", tostring(opts.fps or config.fps), "--quality", tostring(opts.quality or config.quality),
    "--scale", tostring(opts.scale or config.scale), "--max-scale", tostring(opts.max_scale or config.max_scale),
    "--codec", tostring(opts.codec or config.codec), "--mouse", tostring(opts.mouse or config.mouse),
  }
  if ctx and nonempty(ctx.session_id) then cmd[#cmd + 1], cmd[#cmd + 2] = "--session-id", ctx.session_id end
  if not is_remote then
    cmd[#cmd + 1], cmd[#cmd + 2] = "--baguette", find_local_baguette() or "baguette"
  elseif nonempty(config.baguette_bin) then
    cmd[#cmd + 1], cmd[#cmd + 2] = "--baguette", config.baguette_bin
  end
  append_device_set(cmd, is_remote)
  if config.adaptive == false then cmd[#cmd + 1] = "--no-adaptive" end
  if config.bands then cmd[#cmd + 1] = "--bands" end
  if not sim._booted then cmd[#cmd + 1] = "--boot" end

  if is_remote and not nonempty(config.streamer_bin) then
    cmd = { "sh", "-c", REMOTE_PROBE, "--", unpack(cmd, 2) }
  elseif is_remote and cmd[1]:sub(1, 2) == "~/" then
    cmd = { "sh", "-c", 'bin="$HOME/$1"; shift; exec "$bin" "$@"', "--", cmd[1]:sub(3), unpack(cmd, 2) }
  end

  local block_opts = { command = cmd, exit = { on_completion = true } }
  if cmd[1] and cmd[1]:sub(1, 1) == "/" then block_opts.shell = "none" end
  return rex.layout.block{ flavor = "com.superlogical.terminal.shell", options = block_opts }
end

local function open_stream_pane(ctx, sim, kind, opts)
  opts = opts or {}
  local layout, res, err = build_stream_layout(ctx, sim, opts.args), nil, nil
  if kind == "float" then
    res, err = rex.session.new_layer{
      session_id = ctx.session_id, bounds = opts.bounds or config.float_bounds, layout = layout, focus = true,
    }
  else
    res, err = rex.session.new_split{
      session_id = ctx.session_id, anchor_id = opts.anchor_id or ctx.block_id,
      direction = opts.direction or config.split_direction, side = opts.side or config.split_side,
      ratio = opts.ratio or config.split_ratio, layout = layout, focus = true,
    }
  end
  if not res then
    rex.log("error", "rex-baguette: " .. (kind == "float" and "new_layer" or "new_split") .. " failed: " .. tostring(err))
    return nil, tostring(err)
  end
  local bid = res.block_ids and res.block_ids[1] or nil
  if bid then rex.session.set_block_label{ session_id = ctx.session_id, block_id = bid, label = "Sim: " .. (sim.name or "iOS") } end
  return { ok = true, udid = sim.udid, name = sim.name, block_id = bid }, nil
end

local function find_active_sim_block(ctx, kind_filter)
  local view = rex.session.view{ session_id = ctx and ctx.session_id or nil }
  if not view or not view.windows then return nil, nil end
  local win, labels = view.windows[1], {}
  for _, w in ipairs(view.windows) do if w.window_id == view.active_window_id then win = w; break end end
  if not win or not win.layers then return nil, nil end
  for _, b in ipairs(view.blocks or {}) do if b.block_id then labels[b.block_id] = b.label or "" end end
  local function walk(node)
    if not node then return nil end
    local bid = node.block_id or (node.block and node.block.block_id)
    if bid and (labels[bid] or ""):sub(1, 4) == "Sim:" then return bid end
    local s = node.split
    return walk(node.before) or walk(node.after) or (s and (walk(s.before) or walk(s.after)))
  end
  for _, layer in ipairs(win.layers) do
    if not kind_filter or layer.kind == kind_filter then
      local bid = walk(layer.layout or layer.root)
      if bid then return bid, layer end
    end
  end
end

-- MARK: Registered Rex Actions & Bindings

local function to_items(rows)
  local out = {}
  for i, r in ipairs(rows) do out[i] = { id = r[1], title = r[2], icon = r[3] or "terminal" } end
  return out
end

local BUTTON_ITEMS = to_items({
  { "home", "Home", "star" }, { "app-switcher", "App Switcher", "code" }, { "lock", "Lock Screen", "gear" },
  { "volume-up", "Volume Up", "plus" }, { "volume-down", "Volume Down", "tag" }, { "action", "Action Button", "star" },
  { "software-keyboard", "Toggle Keyboard" }, { "pull-down-to-notification-center", "Notification Center", "document" },
  { "pull-down-to-lock-screen", "Lock Screen Pull", "document" },
})
local ORIENTATION_ITEMS = to_items({
  { "portrait", "Portrait" }, { "landscape-left", "Landscape Left" },
  { "landscape-right", "Landscape Right" }, { "portrait-upside-down", "Portrait Upside Down" },
})
local FLOAT_PRESETS = {
  small = { 0.74, 0.16, 0.24, 0.74 }, medium = { 0.66, 0.04, 0.32, 0.92 },
  large = { 0.54, 0.02, 0.44, 0.96 }, wide   = { 0.25, 0.12, 0.72, 0.76 },
}
local FLOAT_PRESET_ITEMS = to_items({
  { "small", "Small (24% width)" }, { "medium", "Medium (32% width)", "star" },
  { "large", "Large (44% width)" }, { "wide", "Wide / Landscape" },
})
local ACTION_FOR_KEY = {
  browser = "baguette_browser", stream = "baguette_stream", stream_float = "baguette_stream_float",
  toggle_float = "baguette_toggle_float", toggle = "baguette_toggle_float",
  pick = "baguette_pick_device", devices = "baguette_pick_device",
  boot = "baguette_boot", shutdown = "baguette_shutdown", button = "baguette_button", rotate = "baguette_rotate",
  type = "baguette_type", screenshot = "baguette_screenshot", heal = "baguette_heal", resize_float = "baguette_resize_float",
}

local function register_actions()
  local function action(spec) spec.category = "Baguette"; rex.action(spec) end
  local function sim_action(spec, ropts, fn)
    spec.args = spec.args or { udid = "string?", device = "string?" }
    spec.run = function(ctx, args)
      args = args or {}
      local opts = {}
      for k, v in pairs(ropts) do opts[k] = v end
      if opts.pick_when_implicit then opts.force_pick = not (args.udid or args.device) end
      local sim = resolve_session_simulator(ctx, args, opts)
      if sim then return fn(ctx, args, sim) end
    end
    action(spec)
  end

  local stream_args = { udid = "string?", device = "string?", pick = "boolean?", fps = "integer?", scale = "integer?", max_scale = "number?" }
  local split_args = { direction = "string?", side = "string?", ratio = "number?" }
  for k, v in pairs(stream_args) do split_args[k] = v end

  for _, cfg in ipairs({
    { "baguette_stream", "Baguette: Stream Simulator (Split)", "Stream this session's simulator (or pick one) inside a split Rex pane",
      "ios simulator iphone ipad stream mobile xcode", split_args, "split", "Stream Simulator (Split)" },
    { "baguette_stream_float", "Baguette: Stream Simulator (Floating)", "Stream this session's simulator (or pick one) in a floating Rex overlay pane",
      "ios simulator iphone float overlay stream mobile", stream_args, "float", "Stream Simulator (Floating)" },
  }) do
    action({
      name = cfg[1], title = cfg[2], description = cfg[3], keywords = cfg[4], args = cfg[5],
      run = function(ctx, args)
        args = args or {}
        local sim, err = resolve_session_simulator(ctx, args, { title = cfg[7], filter = "all" })
        if not sim then return { ok = false, error = err or "no simulator selected" } end
        local out, perr = open_stream_pane(ctx, sim, cfg[6], { args = args, direction = args.direction, side = args.side, ratio = args.ratio })
        return out or { ok = false, error = perr }
      end,
    })
  end
  action({
    name = "baguette_pick_device", title = "Baguette: Pick / Switch Simulator…",
    description = "Bind this Rex session to a specific simulator and switch any open simulator pane to it",
    keywords = "ios simulator switch pick device bind session choose", args = { udid = "string?", device = "string?" },
    run = function(ctx, args)
      local sim, err = resolve_session_simulator(ctx, args or {}, { title = "Pick Simulator for Session", filter = "all", force_pick = true })
      if not sim then return { ok = false, error = err or "no simulator selected" } end
      local existing_block, existing_layer = find_active_sim_block(ctx, nil)
      if existing_block and existing_layer then
        if existing_layer.kind == "floating" then
          rex.session.close_layer{ session_id = ctx.session_id, layer_id = existing_layer.layer_id }
          local out, perr = open_stream_pane(ctx, sim, "float", { bounds = existing_layer.bounds })
          return out or { ok = false, error = perr }
        end
        local out, perr = open_stream_pane(ctx, sim, "split", { anchor_id = existing_block, ratio = 0.5 })
        if not out then return { ok = false, error = perr } end
        rex.call("block.close", { session_id = ctx.session_id, block_id = existing_block })
        return out
      end
      local out, perr = open_stream_pane(ctx, sim, "split", {})
      return out or { ok = false, error = perr }
    end,
  })
  action({
    name = "baguette_toggle_float", title = "Baguette: Toggle Floating Simulator",
    description = "Show or minimize the floating simulator pane, or launch this session's simulator",
    keywords = "ios simulator float toggle show hide",
    run = function(ctx)
      local _, layer = find_active_sim_block(ctx, "floating")
      if layer and layer.layer_id then
        local minimized = layer.state == "minimized"
        rex.session.set_layer_state{ session_id = ctx.session_id, layer_id = layer.layer_id, state = minimized and "normal" or "minimized", focus = minimized or nil }
        return
      end
      local sim = resolve_session_simulator(ctx, nil, { title = "Stream Simulator (Floating)", filter = "all", auto_single_running = true })
      if sim then open_stream_pane(ctx, sim, "float", {}) end
    end,
  })
  sim_action({ name = "baguette_browser", title = "Baguette: Open Simulator in Browser",
    description = "Open this simulator on an existing loopback baguette serve instance",
    keywords = "ios simulator browser webrtc" },
    { title = "Open Simulator in Browser", filter = "all" },
    function(ctx, _, sim)
      local port = tonumber(config.browser_port)
      if not port or port < 1 or port > 65535 or port % 1 ~= 0 or not sim.udid:match("^[%w%-]+$") then
        return { ok = false, error = "Invalid browser port or simulator ID" }
      end
      local url = string.format("http://localhost:%d/devices/%s", port, sim.udid)
      local res, err
      if should_use_session_host(ctx) then
        res, err = rex.exec.session({ "rex", "open", url }, { block = ctx.block_id, timeout = 10 })
      else
        res, err = rex.exec({ "/usr/bin/open", url }, { timeout = 10 })
      end
      if not res or not res.ok then return { ok = false, error = err or "Could not open simulator URL" } end
      return { ok = true, url = url }
    end)
  sim_action({ name = "baguette_boot", title = "Baguette: Boot Simulator…",
    description = "Boot a shutdown iOS simulator headlessly via Baguette", keywords = "ios simulator boot start headless" },
    { title = "Boot Simulator", filter = "shutdown", pick_when_implicit = true, no_fallback = true },
    function(ctx, _, sim) exec_baguette(ctx, { "boot", "--udid", sim.udid }, { timeout = 60 }) end)
  sim_action({ name = "baguette_shutdown", title = "Baguette: Shutdown Simulator…",
    description = "Shut down a booted iOS simulator", keywords = "ios simulator shutdown stop kill" },
    { title = "Shutdown Simulator", filter = "running", pick_when_implicit = true, save = false, no_fallback = true },
    function(ctx, _, sim) exec_baguette(ctx, { "shutdown", "--udid", sim.udid }, { timeout = 30 }) end)
  sim_action({ name = "baguette_button", title = "Baguette: Press Hardware Button…",
    description = "Send a hardware button press (Home, App Switcher, Lock, Volume, etc.) to this session's simulator",
    keywords = "ios simulator home lock volume switcher button hardware", args = { udid = "string?", device = "string?", button = "string?" } },
    { title = "Target Simulator", filter = "running", auto_single_running = true },
    function(ctx, args, sim)
      local btn = nonempty(args.button) and args.button or rex.ui.pick{ title = "Hardware Button (" .. (sim.name or sim.udid:sub(1, 8)) .. ")", items = BUTTON_ITEMS }
      if btn then exec_baguette(ctx, { "press", "--udid", sim.udid, "--button", btn }, { timeout = 10 }) end
    end)
  sim_action({ name = "baguette_rotate", title = "Baguette: Rotate Simulator…",
    description = "Change this session's simulator interface orientation", keywords = "ios simulator rotate orientation landscape portrait",
    args = { udid = "string?", device = "string?", orientation = "string?" } },
    { title = "Rotate Simulator", filter = "running", auto_single_running = true },
    function(ctx, args, sim)
      local ori = nonempty(args.orientation) and args.orientation or rex.ui.pick{ title = "Orientation (" .. (sim.name or sim.udid:sub(1, 8)) .. ")", items = ORIENTATION_ITEMS }
      if ori then exec_baguette(ctx, { "orientation", "--udid", sim.udid, ori }, { timeout = 10 }) end
    end)
  sim_action({ name = "baguette_type", title = "Baguette: Send Text to Simulator…",
    description = "Prompt for text and paste it into this session's simulator (full Unicode support)",
    keywords = "ios simulator type paste text keyboard input", args = { udid = "string?", device = "string?", text = "string?" } },
    { title = "Target Simulator", filter = "running", auto_single_running = true },
    function(ctx, args, sim)
      local text = args.text or rex.ui.input{ title = "Send text to " .. (sim.name or "simulator"), placeholder = "Type text to paste into the focused field…", confirm = "Send" }
      if nonempty(text) then exec_baguette(ctx, { "input", "--udid", sim.udid }, { stdin = rex.json.encode({ type = "paste", text = text }) .. "\n", timeout = 10 }) end
    end)
  sim_action({ name = "baguette_screenshot", title = "Baguette: Save Screenshot…",
    description = "Capture a screenshot of this session's simulator to disk", keywords = "ios simulator screenshot capture image",
    args = { udid = "string?", device = "string?", output = "string?" } },
    { title = "Screenshot Simulator", filter = "running", auto_single_running = true },
    function(ctx, args, sim)
      local is_remote, out_path = should_use_session_host(ctx), args.output
      if not nonempty(out_path) then
        local dir = is_remote and "~/Desktop" or ((os.getenv("HOME") or ".") .. "/Desktop")
        out_path = rex.ui.input{ title = "Save simulator screenshot", value = dir .. "/sim-" .. os.date("%Y%m%d-%H%M%S") .. ".jpg", confirm = "Save" }
        if not nonempty(out_path) then return end
      end
      exec_baguette(ctx, { "screenshot", "--udid", sim.udid, "--output", is_remote and out_path or expand_home(out_path) }, { timeout = 15 })
    end)
  sim_action({ name = "baguette_heal", title = "Baguette: Heal Simulator Input (Xcode 27)…",
    description = "Reclaim touch input from Xcode 27 Device Hub (restarts SpringBoard on this session's simulator)",
    keywords = "ios simulator heal repair input device hub touch stuck xcode" },
    { title = "Heal Simulator Input", filter = "running", auto_single_running = true },
    function(ctx, _, sim) exec_baguette(ctx, { "heal", "--udid", sim.udid }, { timeout = 30 }) end)
  action({
    name = "baguette_resize_float", title = "Baguette: Resize Floating Simulator…",
    description = "Change the size of an open floating simulator overlay pane",
    keywords = "ios simulator resize float size small medium large", args = { preset = "string?" },
    run = function(ctx, args)
      args = args or {}
      local _, layer = find_active_sim_block(ctx, "floating")
      if not layer or not layer.layer_id then return { ok = false, error = "no floating simulator pane found in active window" } end
      local preset = nonempty(args.preset) and args.preset or rex.ui.pick{ title = "Floating Simulator Size", items = FLOAT_PRESET_ITEMS }
      if not preset then return end
      local bounds = FLOAT_PRESETS[preset]
      if not bounds then return { ok = false, error = "unknown preset: " .. tostring(preset) } end
      rex.session.resize_layer{ session_id = ctx.session_id, layer_id = layer.layer_id, bounds = bounds }
      return { ok = true, preset = preset }
    end,
  })
end

function M.setup(opts)
  config = {}
  for k, v in pairs(DEFAULT_CONFIG) do config[k] = v end
  if type(opts) == "table" then for k, v in pairs(opts) do config[k] = v end end
  register_actions()
  local map = (type(config.keys) == "table" and config.keys)
    or (config.bindings == true and DEFAULT_BINDINGS)
    or (type(config.bindings) == "table" and config.bindings)
  if map then
    for name, key in pairs(map) do
      if ACTION_FOR_KEY[name] and nonempty(key) then rex.bind(key, ACTION_FOR_KEY[name]) end
    end
  end
end

return M
