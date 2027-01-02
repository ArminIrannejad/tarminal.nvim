--- Shell terminal lifecycle and the run/exec pipeline

local config = require("tarminal.config")
local errors = require("tarminal.errors")
local platform = require("tarminal.platform")
local state = require("tarminal.state")
local term = require("tarminal.term")
local util = require("tarminal.util")

local M = {}

local sh_quote = util.sh_quote

local last_content_row = term.last_content_row

-- a printf that erases the echoed prompt line so only the shown command remains
-- the prompt is read off the screen so a miscount just leaves the echo
-- rows from a cancelled prompt down to the current one are wiped as well
---@param old_line string|nil text of old_row when it may be output with no prompt under it yet
---@param rest string|nil plumbing typed after the printf when no hook runs it
---@return string|nil
local function mask_echo(buf, win, old_row, old_line, cmd, rest)
  local row = last_content_row(buf)
  local line = vim.api.nvim_buf_get_lines(buf, row - 1, row, false)[1]
  if not line or not vim.api.nvim_win_is_valid(win) then
    return nil
  end
  local info = vim.fn.getwininfo(win)[1]
  local width = info.width - info.textoff
  -- a right prompt is cut at the gap before it
  if vim.fn.strdisplaywidth(line) >= width - 1 then
    line = line:match("^(.-%S)%s%s+%S.-$") or line
  end
  line = line:gsub("%s+$", "")
  -- ^C lands on a prompt but leaves finished output as it was so keep that row
  if old_line and old_row > 0 then
    local now = vim.api.nvim_buf_get_lines(buf, old_row - 1, old_row, false)[1]
    if now == old_line and now:gsub("%s+$", "") ~= line then
      old_row = old_row + 1
    end
  end
  local prompt = vim.fn.strdisplaywidth(line)
  local above = old_row > 0 and old_row < row and row - old_row or 0
  local rows, mask = 1, nil
  for _ = 1, 3 do
    mask = "printf '\\033[" .. (rows + above) .. "A\\r\\033[J'"
    local typed = rest and mask .. " && " .. rest or cmd
    -- prompt then its trailing space then the sent line with its leading space
    local need = math.ceil((prompt + 2 + vim.fn.strdisplaywidth(typed)) / width)
    if need == rows then
      break
    end
    rows = need
  end
  if rows + above >= info.height then
    return nil
  end
  return mask
end

-- the command as shown over its output with paths inside dir made relative
local function display_cmd(cmd, dir)
  local shown = cmd:gsub(vim.pesc("'" .. dir .. "/"), "'")
  return (shown:gsub("'([%w%._/%-]+)'", "%1"))
end

local function get_or_create_shell_term()
  local buf = term.find_live_terminal("is_shell", true)
  if buf then
    return buf, term.ensure_window_for_buf(buf)
  end
  local win
  buf, win = term.open_shell_term(nil, true)
  if not buf then
    return nil
  end
  vim.b[buf].is_shell = true
  util.emit("TarminalOpen", { buf = buf, kind = "shell" })
  term.enable_shell_integration(buf)
  return buf, win, true
end

-- the shell reported or was seen back at its prompt
---@param code integer|nil exit status when the prompt reports it
function M.finish(buf, code)
  local r = state._run
  if not r or r.buf ~= buf then
    return
  end
  state._run = nil
  errors.follow_tail(buf)
  util.emit("TarminalRunDone", {
    buf = buf,
    cmd = r.cmd,
    dir = r.dir,
    code = code,
    duration = (vim.uv.hrtime() - r.start) / 1e6,
  })
end

---@param mark string OSC 133 mark
---@param code integer|nil
function M.prompt_mark(buf, mark, code)
  local r = state._run
  if not r or r.buf ~= buf then
    return
  end
  if mark == "C" then
    r.marked = true
  elseif mark == "D" and r.marked then
    M.finish(buf, code)
  end
end

local DONE_POLL = 200
-- idle polls before a run that never looked busy counts as done
local DONE_IDLE = 2
-- a prompt that marks commands gets longer to report the status itself
local MARKED_IDLE = 10

-- the shell looks idle from the run until it picks the command up
---@return boolean
local function in_flight(buf)
  local r = state._run
  if not r or r.buf ~= buf then
    return false
  end
  return not r.sent or (r.pre ~= nil and vim.fn.filereadable(r.pre) == 1)
end

local function watch_done(buf, id)
  local timer = vim.uv.new_timer()
  local idle, seen_busy = 0, false
  local function stop()
    timer:stop()
    timer:close()
  end
  timer:start(
    DONE_POLL,
    DONE_POLL,
    vim.schedule_wrap(function()
      if timer:is_closing() then
        return
      end
      local r = state._run
      if not r or r.id ~= id or not vim.api.nvim_buf_is_valid(buf) then
        stop()
        return
      end
      local busy = platform.term_busy(buf)
      if busy == nil then
        stop()
        return
      end
      -- a slow shell is idle before it even gets the command
      if not r.sent then
        return
      end
      if busy or platform.shell_has_child(buf) then
        seen_busy, idle = true, 0
        return
      end
      idle = idle + 1
      local need = r.marked and MARKED_IDLE or seen_busy and 1 or DONE_IDLE
      if idle >= need then
        stop()
        M.finish(buf)
      end
    end)
  )
end

function M.toggle()
  if not term.hide_all() and not term.show_hidden() then
    get_or_create_shell_term()
  end
end

---@param file string|nil source a run was built from
local function execute_in_shell(cmd, dir, file)
  local code_win = vim.api.nvim_get_current_win()

  local existing = term.find_live_terminal("is_shell", true)
  -- asked before the probe or a command picked up in between is missed
  local waiting = existing and in_flight(existing)
  local busy = existing and platform.term_busy(existing, true)
  if waiting or busy then
    term.ensure_window_for_buf(existing)
    vim.api.nvim_set_current_win(code_win)
    vim.notify("Terminal is busy; interrupt the running command first", vim.log.levels.WARN)
    return
  end
  -- only on a shell known idle or ^C could kill a live command
  local cancel_pending = busy == false

  local term_buf, term_win, fresh = get_or_create_shell_term()
  if not term_buf then
    vim.api.nvim_set_current_win(code_win)
    return
  end
  -- whatever was sent last run or exec is what rerun repeats
  state._last_cmd = { cmd = cmd, dir = dir, file = file }

  vim.api.nvim_buf_clear_namespace(term_buf, errors.ns, 0, -1)

  state._run_id = (state._run_id or 0) + 1

  local banner = config.opts.banner and "RUN" or nil
  -- the banner is not unique per run so the pre-send content row keeps
  -- a stale banner from an earlier run out of the search
  local start_row = config.opts.clear_run and 0 or last_content_row(term_buf)
  -- the last run may have printed its output but not be back at the prompt
  local pending = state._run and state._run.buf == term_buf
  local start_line = pending and vim.api.nvim_buf_get_lines(term_buf, start_row - 1, start_row, false)[1] or nil
  local shown = "$ " .. display_cmd(cmd, dir)
  -- a kept run without a banner still needs a row between it and the last
  local lead = not banner and not config.opts.clear_run and "\\n" or ""
  local echo = "printf '" .. lead .. "\\033[2m%s\\033[0m\\n' " .. sh_quote(shown)

  ---@param time string|nil fixed banner time where the shell does not expand it
  local function plumbing(time)
    local steps = { "cd " .. sh_quote(dir) }
    if config.opts.clear_run then
      table.insert(steps, 1, term.CLEAR_SEQ)
    end
    if banner then
      local stamp = time or "'\"$(date '+%H:%M:%S')\"'"
      steps[#steps + 1] = "printf '\\n===== RUN: " .. stamp .. " =====\\n'"
    end
    steps[#steps + 1] = echo
    return steps
  end

  local mask = not config.opts.clear_run and config.opts.mask_run
  local this = { id = state._run_id, buf = term_buf, cmd = cmd, dir = dir }
  local function send()
    this.sent = true
    local pre = vim.b[term_buf].run_pre
    if pre and vim.b[term_buf].run_hook then
      local lines = plumbing(os.date("%H:%M:%S"))
      local m = mask and mask_echo(term_buf, term_win, start_row, start_line, cmd)
      if m then
        table.insert(lines, 1, m)
      end
      vim.fn.writefile(lines, pre)
      this.pre = pre
      return cmd
    end
    local steps = plumbing()
    steps[#steps + 1] = cmd
    local full = table.concat(steps, " && ")
    local m = mask and start_row > 0 and mask_echo(term_buf, term_win, start_row, start_line, cmd, full)
    return m and m .. " && " .. full or full
  end

  errors.clear_diagnostics()
  local scan = config.opts.park_on_error or config.opts.diagnostics
  if banner or scan then
    errors.watch_run_output(term_buf, banner, start_row, scan)
  end
  if fresh and vim.b[term_buf].run_pre then
    term.after_startup(term_buf, function()
      term.term_send_command(term_buf, send)
    end)
  else
    term.term_send_command(term_buf, send, cancel_pending)
  end
  vim.b[term_buf].term_cwd = dir
  platform.prep_run_cache(term_buf, dir)
  vim.b[term_buf].run_banner = banner
  vim.b[term_buf].run_start_row = start_row
  vim.b[term_buf].run_anchor = nil
  vim.b[term_buf].run_echo = shown

  if state._run then
    M.finish(state._run.buf)
  end
  this.start = vim.uv.hrtime()
  state._run = this
  util.emit("TarminalRunStart", { buf = term_buf, cmd = cmd, dir = dir })
  watch_done(term_buf, state._run_id)

  term.focus_after_send(term_win, code_win, config.opts.follow_run, banner ~= nil)
end

---@class tarminal.RunContext
---@field file string
---@field stem string
---@field dir string
---@field ft string

local function is_compiler(runner)
  local exe = runner:match("%S+") or runner
  exe = exe:match("[^/]+$") or exe
  local unversioned = exe:match("^(.-)%-%d+$")
  for _, name in ipairs(config.opts.compilers) do
    if exe == name or unversioned == name then
      return true
    end
  end
  return false
end

---@return string|nil cmd, boolean run_binary, string|nil args
local function runner_spec(ft)
  local spec = config.opts.runners[ft]
  local cmd, run_binary, args = spec, nil, nil
  if type(spec) == "table" then
    cmd, run_binary, args = spec.cmd, spec.run_binary, spec.args
  end
  if run_binary == nil then
    run_binary = type(cmd) == "string" and is_compiler(cmd)
  end
  return cmd, run_binary, args
end

---@param ctx tarminal.RunContext
---@return string|nil
local function build_runner_command(ctx)
  local runner, run_binary, args = runner_spec(ctx.ft)
  if not runner or type(runner) == "function" then
    return
  end

  local suffix = (args and args ~= "") and (" " .. args) or ""
  local time = config.opts.time_runs and vim.fn.executable("time") == 1 and "time " or ""
  local file = sh_quote(ctx.file)
  if run_binary then
    local stem = ctx.stem
    if stem == vim.fn.fnamemodify(ctx.file, ":t") then
      stem = stem .. ".out"
    end
    local out = sh_quote(stem)
    return ("%s %s%s -o %s && %s./%s"):format(runner, file, suffix, out, time, out)
  end
  return time .. runner .. " " .. file .. suffix
end

local function applies(ft, want)
  if want == nil then
    return true
  end
  return type(want) == "table" and vim.tbl_contains(want, ft) or want == ft
end

---@param ctx tarminal.RunContext
---@return string|nil cmd, string|nil dir
local function project_command(ctx)
  for _, p in ipairs(config.opts.project_runners or {}) do
    if applies(ctx.ft, p.ft) then
      local root = vim.fs.root(ctx.file, p.marker)
      local cmd = p.cmd
      if root and type(cmd) == "function" then
        cmd = cmd(vim.deepcopy(ctx), root)
      end
      if root and cmd then
        return cmd, root
      end
    end
  end
end

local function timed(cmd)
  return config.opts.time_runs and vim.fn.executable("time") == 1 and "time " .. cmd or cmd
end

-- a project runner then a runner function then the filetype runner
---@param ctx tarminal.RunContext
---@return string|nil cmd, string|nil dir
local function resolve_run(ctx)
  local cmd, dir = project_command(ctx)
  if cmd then
    return timed(cmd), dir
  end
  local spec = config.opts.runners[ctx.ft]
  if type(spec) == "function" then
    cmd, dir = spec(vim.deepcopy(ctx))
    return cmd and timed(cmd), dir or ctx.dir
  end
  return build_runner_command(ctx), ctx.dir
end

---@return boolean ok
local function update_buffer(buf)
  local ok, err = pcall(vim.api.nvim_buf_call, buf, function()
    vim.cmd("silent update")
  end)
  if not ok then
    err = tostring(err)
    vim.notify(err:match("(E%d+:[^\n]*)") or err, vim.log.levels.ERROR)
  end
  return ok
end

-- every modified file buffer like :wall minus the unnamed ones it errors on
---@return boolean ok
local function update_all()
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    local bo = vim.bo[buf]
    if bo.modified and bo.buftype == "" and vim.api.nvim_buf_get_name(buf) ~= "" then
      if not update_buffer(buf) then
        return false
      end
    end
  end
  return true
end

---@param buf integer|nil buffer the command builds from
---@return boolean ok
local function save(buf)
  local mode = config.opts.save
  if mode == "none" then
    return true
  elseif mode == "all" then
    return update_all()
  end
  return not buf or update_buffer(buf)
end

-- a re-run reads from disk so save the source if edited
---@return boolean ok
local function save_source(file)
  local src = vim.fn.bufnr(file)
  return save(src ~= -1 and src or nil)
end

-- an exec may build what the current file holds so save it
---@return boolean ok
local function save_current()
  local file = vim.bo.buftype == "" and vim.fn.expand("%:p") ~= ""
  return save(file and vim.api.nvim_get_current_buf() or nil)
end

function M.run()
  local ctx
  local from_file = vim.bo.buftype == "" and vim.fn.expand("%:p") ~= ""
  if from_file then
    if not save_current() then
      return
    end
    local current_file = vim.fn.expand("%:p")
    ctx = {
      file = current_file,
      stem = vim.fn.expand("%:t:r"),
      dir = vim.fn.fnamemodify(current_file, ":h"),
      ft = vim.bo.filetype,
    }
  else
    ctx = state._last_run
    if not ctx then
      vim.notify("Nothing to run from here", vim.log.levels.WARN)
      return
    end
    if not save_source(ctx.file) then
      return
    end
  end

  local runner_cmd, dir = resolve_run(ctx)
  if not runner_cmd then
    -- don't remember an unsupported file (keep the last one that ran)
    vim.notify("No runner configured for filetype: " .. ctx.ft, vim.log.levels.WARN)
    return
  end

  if from_file then
    state._last_run = ctx
  end
  execute_in_shell(runner_cmd, dir, ctx.file)
end

-- repeat the last run or exec as sent and where it ran
function M.rerun()
  local last = state._last_cmd
  if not last then
    vim.notify("Nothing to rerun", vim.log.levels.WARN)
    return
  end
  if last.file then
    if not save_source(last.file) then
      return
    end
  elseif not save_current() then
    return
  end
  execute_in_shell(last.cmd, last.dir, last.file)
end

---@param cmd string expanded command
---@param dir string directory to run it in
local function exec_in(cmd, dir)
  if not save_current() then
    return
  end
  state._last_exec_cmd = cmd
  state._last_exec_dir = dir
  execute_in_shell(cmd, dir)
end

---@param arg string|table|nil command or :Tarminal callback data or nil
---@param verbatim boolean|nil run `arg` as given with no cmdline-special expansion
function M.exec(arg, verbatim)
  local input
  if type(arg) == "string" then
    input = arg
  elseif type(arg) == "table" then
    input = (arg.args or ""):gsub("^%s*%S+%s*", "")
  end

  if not input or input == "" then
    vim.ui.input({ prompt = "exec: ", default = state._last_exec_cmd, completion = "file" }, function(text)
      if not text or text == "" then
        return
      end
      -- the accepted last command reruns where it first ran
      local same = text == state._last_exec_cmd and state._last_exec_dir
      exec_in(text, same or vim.fn.getcwd())
    end)
    return
  end

  local cmd = input
  if not verbatim then
    local ok, expanded = pcall(vim.fn.expandcmd, input)
    if not ok then
      expanded = tostring(expanded)
      vim.notify(expanded:match("(E%d+:[^\n]*)") or expanded, vim.log.levels.ERROR)
      return
    end
    cmd = expanded
  end

  exec_in(cmd, vim.fn.getcwd())
end

M.build_runner_command = build_runner_command
M.resolve_run = resolve_run

return M
