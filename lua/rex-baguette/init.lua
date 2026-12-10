-- rex-baguette: Rex plugin for live iOS simulator streaming via Baguette + Kitty graphics.
--
-- Works with Amber (https://github.com/rawnly/amber):
--   { "min/rex-baguette", opts = { keys = { stream = "alt+cmd+s", toggle_float = "alt+cmd+f" } } }
--
-- Or directly via dofile() after git clone:
--   dofile(os.getenv("HOME") .. "/.local/share/rex-baguette/lua/rex-baguette/init.lua").setup({
--     keys = { stream = "alt+cmd+s", toggle_float = "alt+cmd+f" },
--   })

local M = {}

-- This file is <repo>/lua/rex-baguette/init.lua; launcher is <repo>/bin/rex-baguette.
local ROOT = debug.getinfo(1, "S").source:gsub("^@", ""):match("^(.*)/lua/[^/]+/[^/]+$") or "."

local DEFAULT_CONFIG = {
  baguette_bin    = nil, -- auto-detected locally; "baguette" on remote session hosts
  streamer_bin    = nil, -- defaults to <repo>/bin/rex-baguette (auto-builds on first run)
  device_set      = nil, -- optional custom CoreSimulator device set
  device          = nil, -- optional default simulator name or UDID
  remote          = "auto", -- "auto" | true | false
  fps             = 30,
  quality         = 0.85,
  scale           = 2,
  max_scale       = 1.5, -- cap displayed device size to 1.5x logical points (0 = fill pane)
  codec           = "zlib", -- "zlib" | "raw" | "png"
  mouse           = "auto", -- "auto" | "pixel" | "cell"
  split_direction = "horizontal", -- "horizontal" (side-by-side) | "vertical"
  split_side      = "after",      -- "after" (right/bottom) | "before"
  split_ratio     = 0.68,         -- fraction given to existing pane (0.32 for sim)
  float_bounds    = { 0.66, 0.04, 0.32, 0.92 },
  keys            = nil,   -- table of short action -> key, e.g. { stream = "alt+cmd+s", toggle_float = "alt+cmd+f" }
  bindings        = false, -- legacy alias: true (defaults) | table | false
}

local DEFAULT_BINDINGS = {
  stream       = "alt+cmd+s",
  toggle_float = "alt+cmd+f",
  button       = "alt+cmd+h",
  rotate       = "alt+cmd+r",
}

local config = {}

local function file_exists(path)
  if not path or path == "" then return false end
  local f = io.open(path, "r")
  if f then
    f:close()
    return true
  end
  return false
end

local function read_file(path)
  if not path or path == "" then return nil end
  local f = io.open(path, "r")
  if not f then return nil end
  local content = f:read("*a")
  f:close()
  return content
end

local function expand_home(path)
  if not path then return nil end
  if path:sub(1, 2) == "~/" then
    local home = os.getenv("HOME") or ""
    return home .. path:sub(2)
  end
  return path
end

local function shell_quote(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

-- Quotes an argument for a command line that runs on the session host. A leading `~/` becomes
-- "$HOME"/ so paths such as ~/Desktop/shot.jpg resolve there; plain single quotes would hand
-- the tilde to the program literally.
local function shell_quote_remote(s)
  s = tostring(s)
  if s == "~" then return '"$HOME"' end
  if s:sub(1, 2) == "~/" then
    return '"$HOME"' .. shell_quote(s:sub(2))
  end
  return shell_quote(s)
end

local function shell_join(argv, quote)
  quote = quote or shell_quote
  local parts = {}
  for _, a in ipairs(argv) do
    table.insert(parts, quote(a))
  end
  return table.concat(parts, " ")
end

local function find_local_baguette_bin()
  if config.baguette_bin and config.baguette_bin ~= "" then
    local p = expand_home(config.baguette_bin)
    if file_exists(p) then return p end
    return p
  end
  local home = os.getenv("HOME") or ""
  local candidates = {
    "/opt/homebrew/bin/baguette",
    "/usr/local/bin/baguette",
    home .. "/.local/bin/baguette",
  }
  for _, p in ipairs(candidates) do
    if file_exists(p) then return p end
  end
  return nil
end

local function resolve_baguette_bin(is_remote)
  if is_remote then
    if config.baguette_bin and config.baguette_bin ~= "" then
      return config.baguette_bin
    end
    return "baguette"
  end
  return find_local_baguette_bin() or "baguette"
end

local function resolve_streamer_bin(is_remote)
  if is_remote then
    if config.streamer_bin and config.streamer_bin ~= "" then
      return config.streamer_bin
    end
    return "rex-baguette-stream"
  end
  if config.streamer_bin and config.streamer_bin ~= "" then
    return expand_home(config.streamer_bin)
  end
  local repo_launcher = ROOT .. "/bin/rex-baguette"
  if file_exists(repo_launcher) then
    return repo_launcher
  end
  local home = os.getenv("HOME") or ""
  local candidates = {
    home .. "/.local/bin/rex-baguette-stream",
    "/opt/homebrew/bin/rex-baguette-stream",
    "/usr/local/bin/rex-baguette-stream",
  }
  for _, p in ipairs(candidates) do
    if file_exists(p) then return p end
  end
  return "rex-baguette-stream"
end

-- Determines whether baguette commands should execute on the session's host
-- (via rex.exec.session) rather than the local client machine (via rex.exec).
local function should_use_session_host(ctx)
  if config.remote == true then return true end
  if config.remote == false then return false end
  if ctx and type(ctx.server) == "string" and ctx.server ~= "" and rex.servers then
    local others = rex.servers()
    if type(others) == "table" then
      for _, label in ipairs(others) do
        if label == ctx.server then
          return true
        end
      end
    end
  end
  if not find_local_baguette_bin() then
    return true
  end
  return false
end

local function with_device_set(argv, is_remote)
  if config.device_set and config.device_set ~= "" then
    table.insert(argv, "--device-set")
    table.insert(argv, is_remote and config.device_set or expand_home(config.device_set))
  end
  return argv
end

-- Runs a baguette subcommand either locally (rex.exec) or on the session host (rex.exec.session).
local function exec_baguette(ctx, sub_argv, opts)
  opts = opts or {}
  local is_remote = should_use_session_host(ctx)
  local argv = { resolve_baguette_bin(is_remote) }
  for _, a in ipairs(sub_argv) do
    table.insert(argv, a)
  end
  with_device_set(argv, is_remote)

  if not is_remote then
    local res, err = rex.exec(argv, {
      timeout = opts.timeout or 15,
      stdin   = opts.stdin,
      stderr  = false,
    })
    if not res then return nil, err end
    return { ok = res.ok, code = res.code, output = res.stdout or "" }, nil
  end

  local env = {}
  local sh_cmd
  if opts.stdin then
    env.REX_BAGUETTE_STDIN = opts.stdin
    sh_cmd = 'printf %s "$REX_BAGUETTE_STDIN" | ' .. shell_join(argv, shell_quote_remote) .. ' 2>/dev/null'
  else
    sh_cmd = shell_join(argv, shell_quote_remote) .. ' 2>/dev/null'
  end

  local res, err = rex.exec.session({ "sh", "-c", sh_cmd }, {
    block   = ctx and ctx.block_id or nil,
    env     = env,
    timeout = opts.timeout or 15,
  })
  if not res then return nil, err end
  return { ok = res.ok, code = res.code, output = res.output or "" }, nil
end

local function extract_json_object(text)
  if not text or text == "" then return nil end
  local start_idx = text:find("{")
  if not start_idx then return nil end
  local after_close = text:match(".*%}()")
  if not after_close then return text:sub(start_idx) end
  return text:sub(start_idx, after_close - 1)
end

-- MARK: Per-Session Sticky Binding Store (~/.cache/rex-baguette/sessions.json)

local function session_store_path()
  local xdg = os.getenv("XDG_CACHE_HOME")
  local base = (xdg and xdg ~= "") and xdg or ((os.getenv("HOME") or "/tmp") .. "/.cache")
  return base .. "/rex-baguette/sessions.json"
end

local function load_session_store()
  local text = read_file(session_store_path())
  if not text or text == "" then return {} end
  local decoded = rex.json.decode(text)
  if type(decoded) == "table" then return decoded end
  return {}
end

local function get_session_binding(session_id)
  if not session_id or session_id == "" then return nil end
  local store = load_session_store()
  local entry = store[session_id]
  if type(entry) == "table" and type(entry.udid) == "string" and entry.udid ~= "" then
    return entry
  end
  return nil
end

local function save_session_binding(session_id, sim)
  if not session_id or session_id == "" or not sim or not sim.udid then return end
  local path = session_store_path()
  local dir = path:match("^(.*)/[^/]+$")
  if dir and dir ~= "" then
    rex.exec({ "/bin/mkdir", "-p", dir }, { timeout = 5, stdout = false, stderr = false })
  end
  local store = load_session_store()
  store[session_id] = {
    udid = sim.udid,
    name = sim.name or sim.udid:sub(1, 8),
  }
  local encoded = rex.json.encode(store, { indent = true })
  if not encoded then return end
  local f = io.open(path, "w")
  if f then
    f:write(encoded .. "\n")
    f:close()
  end
end

-- MARK: Simulator Listing & Smart Matching

local function list_simulators(ctx)
  local res, err = exec_baguette(ctx, { "list", "--json" }, { timeout = 15 })
  if not res then
    return nil, "Failed to run baguette: " .. tostring(err)
  end
  if not res.ok then
    return nil, "baguette list exited with status " .. tostring(res.code)
  end
  local json_text = extract_json_object(res.output) or res.output
  local decoded, derr = rex.json.decode(json_text)
  if not decoded then
    return nil, "Failed to decode baguette list JSON: " .. tostring(derr)
  end

  local running = decoded.running or {}
  local available = decoded.available or {}
  local by_udid = {}
  local all = {}

  for _, s in ipairs(running) do
    if s.udid and not by_udid[s.udid] then
      s._booted = true
      by_udid[s.udid] = s
      table.insert(all, s)
    end
  end
  for _, s in ipairs(available) do
    if s.udid and not by_udid[s.udid] then
      s._booted = (s.state == "Booted")
      by_udid[s.udid] = s
      table.insert(all, s)
    end
  end

  return {
    running   = running,
    available = available,
    all       = all,
    by_udid   = by_udid,
  }, nil
end

-- Matches a query (UDID, UDID prefix, exact name, or substring name) against simulators.
-- Prefers booted simulators when multiple entries match.
local function match_simulator(data, query, exact_only)
  if not data or not query or query == "" then return nil end
  local q = tostring(query):lower()

  -- 1. Exact UDID
  if data.by_udid[query] then return data.by_udid[query] end
  for _, s in ipairs(data.all) do
    if s.udid and s.udid:lower() == q then return s end
  end

  -- 2. Exact name (case-insensitive; data.all has booted sims first)
  for _, s in ipairs(data.all) do
    if s.name and s.name:lower() == q then return s end
  end

  if exact_only then return nil end

  -- 3. UDID prefix
  for _, s in ipairs(data.all) do
    if s.udid and s.udid:lower():sub(1, #q) == q then return s end
  end

  -- 4. Substring name match
  for _, s in ipairs(data.all) do
    if s.name and s.name:lower():find(q, 1, true) then return s end
  end

  return nil
end

local function get_focused_pwd(ctx)
  if not ctx or not ctx.block_id then return nil end
  local res = rex.block.call("com.superlogical.terminal", "pwd", { block_id = ctx.block_id })
  if type(res) == "table" and type(res.pwd) == "string" and res.pwd ~= "" then
    return res.pwd
  end
  return nil
end

local function get_session_label(ctx)
  local view = rex.session.view{ session_id = ctx and ctx.session_id or nil }
  if type(view) == "table" then
    if type(view.label) == "string" and view.label ~= "" then
      return view.label
    end
    if type(view.session) == "table" and type(view.session.label) == "string" and view.session.label ~= "" then
      return view.session.label
    end
  end
  return nil
end

-- Walks up from pwd (up to 4 parents) looking for `.rex-baguette.json`.
local function read_project_config(pwd)
  if not pwd or pwd == "" then return nil end
  local dir = pwd:gsub("/+$", "")
  for _ = 1, 5 do
    if dir == "" then break end
    local text = read_file(dir .. "/.rex-baguette.json")
    if text then
      local obj = rex.json.decode(text)
      if type(obj) == "table" then
        return obj
      end
    end
    local parent = dir:match("^(.*)/[^/]+$")
    if not parent or parent == dir then break end
    dir = parent
  end
  return nil
end

-- Whether a simulator satisfies an action's "all" | "running" | "shutdown" filter.
local function matches_filter(sim, filter)
  if filter == "running" then return sim._booted == true end
  if filter == "shutdown" then return not sim._booted end
  return true
end

-- Opens rex.ui.pick for simulator selection.
-- Must be called directly from an action's run() (never inside pcall).
-- When the picker itself is unavailable (older Rex) and `allow_fallback` is set, falls back to
-- the session's bound simulator or the first booted one. Actions that change simulator state
-- pass false, so they never act on a simulator the user did not choose.
local function pick_simulator_ui(ctx, data, title, filter, allow_fallback)
  local bound = get_session_binding(ctx and ctx.session_id or nil)
  local items = {}
  local seen = {}

  if filter == "all" or filter == "running" then
    for _, sim in ipairs(data.running) do
      if sim.udid and not seen[sim.udid] then
        seen[sim.udid] = true
        local is_cur = bound and bound.udid == sim.udid
        table.insert(items, {
          id       = sim.udid,
          title    = (sim.name or sim.udid) .. (is_cur and " (session)" or ""),
          subtitle = (sim.runtime or "iOS") .. " · " .. sim.udid:sub(1, 8),
          icon     = "star",
          detail   = "Booted",
        })
      end
    end
  end

  if filter == "all" or filter == "shutdown" then
    for _, sim in ipairs(data.available) do
      -- `available` also lists booted simulators; by_udid carries the merged boot state.
      local known = sim.udid and data.by_udid[sim.udid]
      local hidden = filter == "shutdown" and known and known._booted
      if sim.udid and not seen[sim.udid] and not hidden then
        seen[sim.udid] = true
        local is_cur = bound and bound.udid == sim.udid
        table.insert(items, {
          id       = sim.udid,
          title    = (sim.name or sim.udid) .. (is_cur and " (session)" or ""),
          subtitle = (sim.runtime or "iOS") .. " · " .. sim.udid:sub(1, 8),
          icon     = "terminal",
          detail   = sim.state or "Shutdown",
        })
      end
    end
  end

  if #items == 0 then
    rex.log("warn", "rex-baguette: no matching simulators found")
    return nil, "no matching simulators found"
  end

  local udid, why
  if rex.ui and rex.ui.pick then
    udid, why = rex.ui.pick{
      title       = title,
      placeholder = "Filter simulators by name or runtime…",
      items       = items,
    }
  else
    why = "unsupported"
  end

  if not udid then
    if why ~= "cancelled" and why ~= "timeout" then
      if allow_fallback then
        local bound_sim = bound and data.by_udid[bound.udid]
        if bound_sim and matches_filter(bound_sim, filter) then
          return bound_sim, nil
        end
        if filter ~= "shutdown" and data.running[1] then
          return data.running[1], nil
        end
      end
      rex.log("warn", "rex-baguette: simulator picker unavailable (" .. tostring(why)
        .. "); pass udid=... or device=... instead")
    end
    return nil, why
  end
  return data.by_udid[udid], nil
end

-- 4-tier smart simulator resolver for a Rex session:
--   1. Explicit args.udid or args.device
--   2. Saved per-session sticky binding (~/.cache/rex-baguette/sessions.json)
--   3. Project `.rex-baguette.json` or exact match on session label / cwd folder name
--   4. Interactive rex.ui.pick (saved back to the session store)
-- Must be called directly from an action's run() (never inside pcall).
local function resolve_session_simulator(ctx, args, opts)
  args = args or {}
  opts = opts or {}
  local filter = opts.filter or "all"
  local force_pick = opts.force_pick == true or args.pick == true

  local data, err = list_simulators(ctx)
  if not data then
    rex.log("warn", "rex-baguette: " .. tostring(err))
    return nil, err
  end

  local session_id = ctx and ctx.session_id or nil

  -- Tier 1: Explicit argument (udid or device name)
  local explicit = (args.udid and args.udid ~= "" and args.udid)
    or (args.device and args.device ~= "" and args.device)
    or nil
  if explicit then
    local matched = match_simulator(data, explicit, false)
    if matched then
      if opts.save ~= false then save_session_binding(session_id, matched) end
      return matched, nil
    end
    -- Allow raw UDID even if baguette list didn't include it
    if args.udid and args.udid ~= "" then
      return { udid = args.udid, name = args.udid:sub(1, 8), _booted = true }, nil
    end
    return nil, "no simulator matching: " .. tostring(explicit)
  end

  if not force_pick then
    -- Tier 2: Per-session sticky binding
    local bound = get_session_binding(session_id)
    if bound and data.by_udid[bound.udid] then
      local sim = data.by_udid[bound.udid]
      if matches_filter(sim, filter) then
        return sim, nil
      end
    end

    -- Tier 3: Project `.rex-baguette.json`, session label, or cwd folder basename
    local is_remote = should_use_session_host(ctx)
    local pwd = get_focused_pwd(ctx)
    if pwd and not is_remote then
      local proj = read_project_config(pwd)
      if proj then
        local q = proj.udid or proj.device
        local matched = match_simulator(data, q, false)
        if matched and matches_filter(matched, filter) then
          if opts.save ~= false then save_session_binding(session_id, matched) end
          return matched, nil
        end
      end
    end

    -- Exact match against Rex session label (e.g. session "my-ios-app" -> sim "my-ios-app")
    local session_label = get_session_label(ctx)
    if session_label then
      local matched = match_simulator(data, session_label, true)
      if matched and matches_filter(matched, filter) then
        if opts.save ~= false then save_session_binding(session_id, matched) end
        return matched, nil
      end
    end

    -- Exact match against focused pane folder basename (e.g. ~/dev/feature-checkout)
    if pwd then
      local folder = pwd:gsub("/+$", ""):match("([^/]+)$")
      if folder then
        local matched = match_simulator(data, folder, true)
        if matched and matches_filter(matched, filter) then
          if opts.save ~= false then save_session_binding(session_id, matched) end
          return matched, nil
        end
      end
    end

    -- Configured default device in init.lua
    if config.device and config.device ~= "" then
      local matched = match_simulator(data, config.device, false)
      if matched and matches_filter(matched, filter) then
        if opts.save ~= false then save_session_binding(session_id, matched) end
        return matched, nil
      end
    end

    -- For quick actions targeting a running sim, auto-select if only 1 sim is booted
    if opts.auto_single_running and filter == "running" and #data.running == 1 then
      return data.running[1], nil
    end
  end

  -- Tier 4: Interactive Command Palette picker
  local sim, pick_err = pick_simulator_ui(ctx, data, opts.title or "Select Simulator", filter, not opts.no_fallback)
  if sim and opts.save ~= false then
    save_session_binding(session_id, sim)
  end
  return sim, pick_err
end

-- MARK: Pane & Layer Helpers

local function build_streamer_command(ctx, sim, opts)
  opts = opts or {}
  local is_remote = should_use_session_host(ctx)
  local cmd = {
    resolve_streamer_bin(is_remote),
    "--udid", sim.udid,
    "--name", sim.name or sim.udid:sub(1, 8),
    "--fps", tostring(opts.fps or config.fps),
    "--quality", tostring(opts.quality or config.quality),
    "--scale", tostring(opts.scale or config.scale),
    "--max-scale", tostring(opts.max_scale or config.max_scale),
    "--codec", tostring(opts.codec or config.codec),
    "--mouse", tostring(opts.mouse or config.mouse),
  }
  if ctx and ctx.session_id and ctx.session_id ~= "" then
    table.insert(cmd, "--session-id")
    table.insert(cmd, ctx.session_id)
  end
  if not is_remote then
    table.insert(cmd, "--baguette")
    table.insert(cmd, resolve_baguette_bin(false))
  elseif config.baguette_bin and config.baguette_bin ~= "" then
    table.insert(cmd, "--baguette")
    table.insert(cmd, config.baguette_bin)
  end
  if config.device_set and config.device_set ~= "" then
    table.insert(cmd, "--device-set")
    table.insert(cmd, is_remote and config.device_set or expand_home(config.device_set))
  end
  if not sim._booted then
    table.insert(cmd, "--boot")
  end
  return cmd
end

local function build_stream_layout(ctx, sim, opts)
  local is_remote = should_use_session_host(ctx)
  local cmd = build_streamer_command(ctx, sim, opts)

  -- On remote session hosts where streamer_bin wasn't explicitly configured,
  -- probe common clone/Amber locations before falling back to PATH.
  if is_remote and (not config.streamer_bin or config.streamer_bin == "") then
    local args_only = {}
    for i = 2, #cmd do
      table.insert(args_only, cmd[i])
    end
    local probe = table.concat({
      'for p in',
      '  "$(command -v rex-baguette-stream 2>/dev/null || true)"',
      '  "$HOME/.local/share/rex-baguette/bin/rex-baguette"',
      '  "$HOME/.local/share/rex/amber/plugins/rex-baguette/bin/rex-baguette"',
      '  "$HOME/.local/bin/rex-baguette-stream"; do',
      '  [ -n "$p" ] && [ -x "$p" ] && exec "$p" "$@";',
      'done;',
      'echo "rex-baguette not found on host; install rex-baguette on the host Mac" >&2; exit 1',
    }, " ")
    local wrapped = { "sh", "-c", probe, "--" }
    for _, a in ipairs(args_only) do
      table.insert(wrapped, a)
    end
    cmd = wrapped
  elseif is_remote and cmd[1]:sub(1, 2) == "~/" then
    -- A configured streamer_bin such as ~/bin/rex-baguette must be resolved on the host.
    local wrapped = { "sh", "-c", 'bin="$HOME/$1"; shift; exec "$bin" "$@"', "--", cmd[1]:sub(3) }
    for i = 2, #cmd do
      table.insert(wrapped, cmd[i])
    end
    cmd = wrapped
  end

  local block_opts = {
    command = cmd,
    exit    = { on_completion = true },
  }
  if cmd[1] and cmd[1]:sub(1, 1) == "/" then
    block_opts.shell = "none"
  end
  return rex.layout.block{
    flavor  = "com.superlogical.terminal.shell",
    options = block_opts,
  }
end

local function label_created_block(ctx, res, sim_name)
  if res and res.block_ids and res.block_ids[1] then
    rex.session.set_block_label{
      session_id = ctx and ctx.session_id or nil,
      block_id   = res.block_ids[1],
      label      = "Sim: " .. (sim_name or "iOS"),
    }
  end
end

-- Finds an open `Sim:` block (and its layer) in the active window.
local function find_active_sim_block(ctx, kind_filter)
  local view = rex.session.view{ session_id = ctx and ctx.session_id or nil }
  if not view or not view.windows then return nil, nil end

  local active_win = nil
  for _, w in ipairs(view.windows) do
    if w.window_id == view.active_window_id then
      active_win = w
      break
    end
  end
  if not active_win then active_win = view.windows[1] end
  if not active_win or not active_win.layers then return nil, nil end

  local block_labels = {}
  if view.blocks then
    for _, b in ipairs(view.blocks) do
      if b.block_id then
        block_labels[b.block_id] = b.label or ""
      end
    end
  end

  local function find_sim_block_in_tree(node)
    if not node then return nil end
    local bid = node.block_id or (node.block and node.block.block_id)
    if bid then
      local lbl = block_labels[bid] or ""
      if lbl:sub(1, 4) == "Sim:" then return bid end
    end
    local found = find_sim_block_in_tree(node.before)
      or find_sim_block_in_tree(node.after)
    if found then return found end
    if node.split then
      return find_sim_block_in_tree(node.split.before)
        or find_sim_block_in_tree(node.split.after)
    end
    return nil
  end

  for _, layer in ipairs(active_win.layers) do
    if not kind_filter or layer.kind == kind_filter then
      local bid = find_sim_block_in_tree(layer.layout or layer.root)
      if bid then
        return bid, layer
      end
    end
  end
  return nil, nil
end

local function find_floating_sim_layer(ctx)
  local _, layer = find_active_sim_block(ctx, "floating")
  return layer
end

-- MARK: Registered Rex Actions

local function register_actions()
  rex.action{
    name        = "baguette_stream",
    title       = "Baguette: Stream Simulator (Split)",
    description = "Stream this session's simulator (or pick one) inside a split Rex pane",
    category    = "Baguette",
    keywords    = "ios simulator iphone ipad stream mobile xcode",
    args = {
      udid      = "string?",
      device    = "string?",
      pick      = "boolean?",
      direction = "string?",
      side      = "string?",
      ratio     = "number?",
      fps       = "integer?",
      scale     = "integer?",
      max_scale = "number?",
    },
    run = function(ctx, args)
      args = args or {}
      local sim, pick_err = resolve_session_simulator(ctx, args, {
        title  = "Stream Simulator (Split)",
        filter = "all",
      })
      if not sim then
        return { ok = false, error = pick_err or "no simulator selected" }
      end

      local res, err = rex.session.new_split{
        session_id = ctx.session_id,
        anchor_id  = ctx.block_id,
        direction  = args.direction or config.split_direction,
        side       = args.side or config.split_side,
        ratio      = args.ratio or config.split_ratio,
        layout     = build_stream_layout(ctx, sim, args),
        focus      = true,
      }
      if not res then
        rex.log("error", "rex-baguette: new_split failed: " .. tostring(err))
        return { ok = false, error = tostring(err) }
      end
      label_created_block(ctx, res, sim.name)
      return {
        ok       = true,
        udid     = sim.udid,
        name     = sim.name,
        block_id = res.block_ids and res.block_ids[1] or nil,
      }
    end,
  }

  rex.action{
    name        = "baguette_stream_float",
    title       = "Baguette: Stream Simulator (Floating)",
    description = "Stream this session's simulator (or pick one) in a floating Rex overlay pane",
    category    = "Baguette",
    keywords    = "ios simulator iphone float overlay stream mobile",
    args = {
      udid      = "string?",
      device    = "string?",
      pick      = "boolean?",
      fps       = "integer?",
      scale     = "integer?",
      max_scale = "number?",
    },
    run = function(ctx, args)
      args = args or {}
      local sim, pick_err = resolve_session_simulator(ctx, args, {
        title  = "Stream Simulator (Floating)",
        filter = "all",
      })
      if not sim then
        return { ok = false, error = pick_err or "no simulator selected" }
      end

      local res, err = rex.session.new_layer{
        session_id = ctx.session_id,
        bounds     = config.float_bounds,
        layout     = build_stream_layout(ctx, sim, args),
        focus      = true,
      }
      if not res then
        rex.log("error", "rex-baguette: new_layer failed: " .. tostring(err))
        return { ok = false, error = tostring(err) }
      end
      label_created_block(ctx, res, sim.name)
      return {
        ok       = true,
        udid     = sim.udid,
        name     = sim.name,
        block_id = res.block_ids and res.block_ids[1] or nil,
      }
    end,
  }

  rex.action{
    name        = "baguette_pick_device",
    title       = "Baguette: Pick / Switch Simulator…",
    description = "Bind this Rex session to a specific simulator and switch any open simulator pane to it",
    category    = "Baguette",
    keywords    = "ios simulator switch pick device bind session choose",
    args = {
      udid   = "string?",
      device = "string?",
    },
    run = function(ctx, args)
      args = args or {}
      local sim, pick_err = resolve_session_simulator(ctx, args, {
        title      = "Pick Simulator for Session",
        filter     = "all",
        force_pick = true,
      })
      if not sim then
        return { ok = false, error = pick_err or "no simulator selected" }
      end

      local existing_block, existing_layer = find_active_sim_block(ctx, nil)
      if existing_block and existing_layer then
        local is_float = (existing_layer.kind == "floating")
        local bounds = existing_layer.bounds or config.float_bounds
        if is_float then
          rex.session.close_layer{
            session_id = ctx.session_id,
            layer_id   = existing_layer.layer_id,
          }
          local res, err = rex.session.new_layer{
            session_id = ctx.session_id,
            bounds     = bounds,
            layout     = build_stream_layout(ctx, sim, nil),
            focus      = true,
          }
          if not res then
            rex.log("error", "rex-baguette: new_layer failed: " .. tostring(err))
            return { ok = false, error = tostring(err) }
          end
          label_created_block(ctx, res, sim.name)
          return { ok = true, udid = sim.udid, name = sim.name, block_id = res.block_ids and res.block_ids[1] }
        else
          -- Replace tiled sim pane in place: split next to it, then close old pane.
          local res, err = rex.session.new_split{
            session_id = ctx.session_id,
            anchor_id  = existing_block,
            direction  = config.split_direction,
            side       = config.split_side,
            ratio      = 0.5,
            layout     = build_stream_layout(ctx, sim, nil),
            focus      = true,
          }
          if not res then
            -- Keep the existing pane rather than closing it with nothing to replace it.
            rex.log("error", "rex-baguette: new_split failed: " .. tostring(err))
            return { ok = false, error = tostring(err) }
          end
          rex.call("block.close", {
            session_id = ctx.session_id,
            block_id   = existing_block,
          })
          label_created_block(ctx, res, sim.name)
          return { ok = true, udid = sim.udid, name = sim.name, block_id = res.block_ids and res.block_ids[1] }
        end
      end

      -- No simulator pane open yet: open a new split with the picked simulator.
      local res, err = rex.session.new_split{
        session_id = ctx.session_id,
        anchor_id  = ctx.block_id,
        direction  = config.split_direction,
        side       = config.split_side,
        ratio      = config.split_ratio,
        layout     = build_stream_layout(ctx, sim, nil),
        focus      = true,
      }
      if not res then
        return { ok = false, error = tostring(err) }
      end
      label_created_block(ctx, res, sim.name)
      return { ok = true, udid = sim.udid, name = sim.name, block_id = res.block_ids and res.block_ids[1] }
    end,
  }

  rex.action{
    name        = "baguette_toggle_float",
    title       = "Baguette: Toggle Floating Simulator",
    description = "Show or minimize the floating simulator pane, or launch this session's simulator",
    category    = "Baguette",
    keywords    = "ios simulator float toggle show hide",
    run = function(ctx)
      local layer = find_floating_sim_layer(ctx)
      if layer and layer.layer_id then
        if layer.state == "minimized" then
          rex.session.set_layer_state{
            session_id = ctx.session_id,
            layer_id   = layer.layer_id,
            state      = "normal",
            focus      = true,
          }
        else
          rex.session.set_layer_state{
            session_id = ctx.session_id,
            layer_id   = layer.layer_id,
            state      = "minimized",
          }
        end
        return
      end

      local sim = resolve_session_simulator(ctx, nil, {
        title               = "Stream Simulator (Floating)",
        filter              = "all",
        auto_single_running = true,
      })
      if not sim then return end

      local res, err = rex.session.new_layer{
        session_id = ctx.session_id,
        bounds     = config.float_bounds,
        layout     = build_stream_layout(ctx, sim, nil),
        focus      = true,
      }
      if not res then
        rex.log("error", "rex-baguette: new_layer failed: " .. tostring(err))
        return
      end
      label_created_block(ctx, res, sim.name)
    end,
  }

  rex.action{
    name        = "baguette_boot",
    title       = "Baguette: Boot Simulator…",
    description = "Boot a shutdown iOS simulator headlessly via Baguette",
    category    = "Baguette",
    keywords    = "ios simulator boot start headless",
    args        = { udid = "string?", device = "string?" },
    run = function(ctx, args)
      args = args or {}
      local sim = resolve_session_simulator(ctx, args, {
        title       = "Boot Simulator",
        filter      = "shutdown",
        force_pick  = not (args.udid or args.device),
        no_fallback = true,
      })
      if not sim then return end
      exec_baguette(ctx, { "boot", "--udid", sim.udid }, { timeout = 60 })
    end,
  }

  rex.action{
    name        = "baguette_shutdown",
    title       = "Baguette: Shutdown Simulator…",
    description = "Shut down a booted iOS simulator",
    category    = "Baguette",
    keywords    = "ios simulator shutdown stop kill",
    args        = { udid = "string?", device = "string?" },
    run = function(ctx, args)
      args = args or {}
      local sim = resolve_session_simulator(ctx, args, {
        title       = "Shutdown Simulator",
        filter      = "running",
        force_pick  = not (args.udid or args.device),
        save        = false,
        no_fallback = true,
      })
      if not sim then return end
      exec_baguette(ctx, { "shutdown", "--udid", sim.udid }, { timeout = 30 })
    end,
  }

  rex.action{
    name        = "baguette_button",
    title       = "Baguette: Press Hardware Button…",
    description = "Send a hardware button press (Home, App Switcher, Lock, Volume, etc.) to this session's simulator",
    category    = "Baguette",
    keywords    = "ios simulator home lock volume switcher button hardware",
    args = {
      udid   = "string?",
      device = "string?",
      button = "string?",
    },
    run = function(ctx, args)
      args = args or {}
      local sim = resolve_session_simulator(ctx, args, {
        title               = "Target Simulator",
        filter              = "running",
        auto_single_running = true,
      })
      if not sim then return end

      local button = args.button
      if not button or button == "" then
        button = rex.ui.pick{
          title = "Hardware Button (" .. (sim.name or sim.udid:sub(1, 8)) .. ")",
          items = {
            { id = "home",                              title = "Home",                icon = "star" },
            { id = "app-switcher",                      title = "App Switcher",        icon = "code" },
            { id = "lock",                              title = "Lock Screen",         icon = "gear" },
            { id = "volume-up",                         title = "Volume Up",           icon = "plus" },
            { id = "volume-down",                       title = "Volume Down",         icon = "tag" },
            { id = "action",                            title = "Action Button",       icon = "star" },
            { id = "software-keyboard",                 title = "Toggle Keyboard",     icon = "terminal" },
            { id = "pull-down-to-notification-center",  title = "Notification Center", icon = "document" },
            { id = "pull-down-to-lock-screen",          title = "Lock Screen Pull",    icon = "document" },
          },
        }
        if not button then return end
      end

      exec_baguette(ctx, { "press", "--udid", sim.udid, "--button", button }, { timeout = 10 })
    end,
  }

  rex.action{
    name        = "baguette_rotate",
    title       = "Baguette: Rotate Simulator…",
    description = "Change this session's simulator interface orientation",
    category    = "Baguette",
    keywords    = "ios simulator rotate orientation landscape portrait",
    args = {
      udid        = "string?",
      device      = "string?",
      orientation = "string?",
    },
    run = function(ctx, args)
      args = args or {}
      local sim = resolve_session_simulator(ctx, args, {
        title               = "Rotate Simulator",
        filter              = "running",
        auto_single_running = true,
      })
      if not sim then return end

      local orientation = args.orientation
      if not orientation or orientation == "" then
        orientation = rex.ui.pick{
          title = "Orientation (" .. (sim.name or sim.udid:sub(1, 8)) .. ")",
          items = {
            { id = "portrait",             title = "Portrait",             icon = "terminal" },
            { id = "landscape-left",       title = "Landscape Left",       icon = "terminal" },
            { id = "landscape-right",      title = "Landscape Right",      icon = "terminal" },
            { id = "portrait-upside-down", title = "Portrait Upside Down", icon = "terminal" },
          },
        }
        if not orientation then return end
      end

      exec_baguette(ctx, { "orientation", "--udid", sim.udid, orientation }, { timeout = 10 })
    end,
  }

  rex.action{
    name        = "baguette_type",
    title       = "Baguette: Send Text to Simulator…",
    description = "Prompt for text and paste it into this session's simulator (full Unicode support)",
    category    = "Baguette",
    keywords    = "ios simulator type paste text keyboard input",
    args = {
      udid   = "string?",
      device = "string?",
      text   = "string?",
    },
    run = function(ctx, args)
      args = args or {}
      local sim = resolve_session_simulator(ctx, args, {
        title               = "Target Simulator",
        filter              = "running",
        auto_single_running = true,
      })
      if not sim then return end

      local text = args.text
      if not text then
        text = rex.ui.input{
          title       = "Send text to " .. (sim.name or "simulator"),
          placeholder = "Type text to paste into the focused field…",
          confirm     = "Send",
        }
        if not text or text == "" then return end
      end

      local payload = rex.json.encode({ type = "paste", text = text }) .. "\n"
      exec_baguette(ctx, { "input", "--udid", sim.udid }, { stdin = payload, timeout = 10 })
    end,
  }

  rex.action{
    name        = "baguette_screenshot",
    title       = "Baguette: Save Screenshot…",
    description = "Capture a screenshot of this session's simulator to disk",
    category    = "Baguette",
    keywords    = "ios simulator screenshot capture image",
    args = {
      udid   = "string?",
      device = "string?",
      output = "string?",
    },
    run = function(ctx, args)
      args = args or {}
      local sim = resolve_session_simulator(ctx, args, {
        title               = "Screenshot Simulator",
        filter              = "running",
        auto_single_running = true,
      })
      if not sim then return end

      local out_path = args.output
      if not out_path or out_path == "" then
        local is_remote = should_use_session_host(ctx)
        local default_path = (is_remote and "~/Desktop" or ((os.getenv("HOME") or ".") .. "/Desktop"))
          .. "/sim-" .. os.date("%Y%m%d-%H%M%S") .. ".jpg"
        out_path = rex.ui.input{
          title   = "Save simulator screenshot",
          value   = default_path,
          confirm = "Save",
        }
        if not out_path or out_path == "" then return end
      end

      local is_remote = should_use_session_host(ctx)
      exec_baguette(ctx, {
        "screenshot", "--udid", sim.udid, "--output", is_remote and out_path or expand_home(out_path)
      }, { timeout = 15 })
    end,
  }

  rex.action{
    name        = "baguette_heal",
    title       = "Baguette: Heal Simulator Input (Xcode 27)…",
    description = "Reclaim touch input from Xcode 27 Device Hub (restarts SpringBoard on this session's simulator)",
    category    = "Baguette",
    keywords    = "ios simulator heal repair input device hub touch stuck xcode",
    args        = { udid = "string?", device = "string?" },
    run = function(ctx, args)
      args = args or {}
      local sim = resolve_session_simulator(ctx, args, {
        title               = "Heal Simulator Input",
        filter              = "running",
        auto_single_running = true,
      })
      if not sim then return end
      exec_baguette(ctx, { "heal", "--udid", sim.udid }, { timeout = 30 })
    end,
  }

  rex.action{
    name        = "baguette_resize_float",
    title       = "Baguette: Resize Floating Simulator…",
    description = "Change the size of an open floating simulator overlay pane",
    category    = "Baguette",
    keywords    = "ios simulator resize float size small medium large",
    args        = { preset = "string?" },
    run = function(ctx, args)
      args = args or {}
      local layer = find_floating_sim_layer(ctx)
      if not layer or not layer.layer_id then
        return { ok = false, error = "no floating simulator pane found in active window" }
      end

      local presets = {
        small  = { 0.74, 0.16, 0.24, 0.74 },
        medium = { 0.66, 0.04, 0.32, 0.92 },
        large  = { 0.54, 0.02, 0.44, 0.96 },
        wide   = { 0.25, 0.12, 0.72, 0.76 },
      }

      local preset = args.preset
      if not preset or preset == "" then
        preset = rex.ui.pick{
          title = "Floating Simulator Size",
          items = {
            { id = "small",  title = "Small (24% width)",  icon = "terminal" },
            { id = "medium", title = "Medium (32% width)", icon = "star" },
            { id = "large",  title = "Large (44% width)",  icon = "terminal" },
            { id = "wide",   title = "Wide / Landscape",   icon = "terminal" },
          },
        }
        if not preset then return end
      end

      local bounds = presets[preset]
      if not bounds then return { ok = false, error = "unknown preset: " .. tostring(preset) } end
      rex.session.resize_layer{
        session_id = ctx.session_id,
        layer_id   = layer.layer_id,
        bounds     = bounds,
      }
      return { ok = true, preset = preset }
    end,
  }
end

local function register_bindings()
  local map = nil
  if type(config.keys) == "table" then
    map = config.keys
  elseif config.bindings == true then
    map = DEFAULT_BINDINGS
  elseif type(config.bindings) == "table" then
    map = config.bindings
  end
  if not map then return end

  local action_for_key = {
    stream       = "baguette_stream",
    stream_float = "baguette_stream_float",
    toggle_float = "baguette_toggle_float",
    toggle       = "baguette_toggle_float",
    pick         = "baguette_pick_device",
    devices      = "baguette_pick_device",
    boot         = "baguette_boot",
    shutdown     = "baguette_shutdown",
    button       = "baguette_button",
    rotate       = "baguette_rotate",
    type         = "baguette_type",
    screenshot   = "baguette_screenshot",
    heal         = "baguette_heal",
    resize_float = "baguette_resize_float",
  }

  for name, key in pairs(map) do
    local action = action_for_key[name]
    if action and type(key) == "string" and key ~= "" then
      rex.bind(key, action)
    end
  end
end

function M.setup(opts)
  config = {}
  for k, v in pairs(DEFAULT_CONFIG) do
    config[k] = v
  end
  if type(opts) == "table" then
    for k, v in pairs(opts) do
      config[k] = v
    end
  end

  register_actions()
  register_bindings()
end

return M
