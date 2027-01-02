local helpers = require("tests.helpers")

describe("tarminal run", function()
  local tarminal = require("tarminal")
  local platform = require("tarminal.platform")
  local run = require("tarminal.run")
  local term = require("tarminal.term")

  local banner_rows = helpers.banner_rows
  local wait_run_finished = helpers.wait_run_finished
  local stdin_capture_shell = helpers.stdin_capture_shell
  local wait_capture = helpers.wait_capture
  local find_term_buf = helpers.find_term_buf

  helpers.hooks()

  it("reuses a custom terminal tab when running twice from code", function()
    tarminal.setup({
      clear_run = false,
      layout = function()
        vim.cmd("tabnew")
        return vim.api.nvim_get_current_win()
      end,
    })
    local code_win = vim.api.nvim_get_current_win()
    tarminal.exec("echo first_tab_run", true)
    local buf = find_term_buf()
    assert.is_true(wait_run_finished(buf, 1, "first_tab_run"))
    vim.api.nvim_set_current_win(code_win)
    tarminal.exec("echo second_tab_run", true)
    assert.equals(2, #vim.api.nvim_list_tabpages())
    assert.is_true(wait_run_finished(buf, 1, "second_tab_run"))
  end)

  it("jumps from a custom terminal tab to the last code window", function()
    local file = vim.fn.resolve(vim.fn.tempname()) .. ".c"
    vim.fn.writefile({ "int a;", "int b;" }, file)
    tarminal.setup({
      close_on_jump = true,
      layout = function()
        vim.cmd("tabnew")
        return vim.api.nvim_get_current_win()
      end,
    })
    local code_win = vim.api.nvim_get_current_win()
    tarminal.exec("echo " .. vim.fn.shellescape(file .. ":2:1: error: synthetic"), true)
    local buf = find_term_buf()
    assert.is_true(wait_run_finished(buf, 1, file .. ":2:1:"))
    local win = term.find_win_for_buf(buf)
    if not win then
      vim.cmd("tablast")
      win = vim.api.nvim_get_current_win()
    end
    vim.api.nvim_set_current_win(win)
    for row, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
      if vim.startswith(vim.trim(line), file .. ":2:1:") then
        vim.api.nvim_win_set_cursor(win, { row, 0 })
        break
      end
    end
    tarminal.jump_to_error()
    vim.fn.delete(file)
    assert.equals(code_win, vim.api.nvim_get_current_win())
    assert.same({ 2, 0 }, vim.api.nvim_win_get_cursor(0))
    assert.equals(1, #vim.api.nvim_list_tabpages())
  end)

  for _, layout in ipairs({ "split", "float" }) do
    for _, follow in ipairs({ "focus", "none" }) do
      it("opens a " .. layout .. " in the originating tab with follow_run=" .. follow, function()
        tarminal.setup({
          layout = layout,
          follow_run = follow,
          clear_run = false,
          park_on_error = false,
        })
        local first_tab = vim.api.nvim_get_current_tabpage()
        tarminal.exec("echo first_tab_run", true)
        local buf = find_term_buf()
        assert.is_true(wait_run_finished(buf, 1, "first_tab_run"))
        local first_win = term.find_win_for_buf(buf)
        assert.equals(first_tab, vim.api.nvim_win_get_tabpage(first_win))

        vim.cmd("tabnew")
        local second_tab = vim.api.nvim_get_current_tabpage()
        local code_win = vim.api.nvim_get_current_win()
        tarminal.exec("echo second_tab_run", true)
        assert.is_true(wait_run_finished(buf, 1, "second_tab_run"))

        assert.equals(second_tab, vim.api.nvim_get_current_tabpage())
        local second_win = term.find_win_for_buf(buf)
        assert.is_not_nil(second_win)
        assert.equals(second_tab, vim.api.nvim_win_get_tabpage(second_win))
        assert.is_not_equal(first_win, second_win)
        assert.equals(buf, vim.api.nvim_win_get_buf(first_win))
        assert.equals(buf, vim.api.nvim_win_get_buf(second_win))
        assert.equals(layout == "float", vim.api.nvim_win_get_config(second_win).relative ~= "")
        assert.equals(follow == "focus" and second_win or code_win, vim.api.nvim_get_current_win())
      end)
    end
  end

  it("prefers a local code window when jumping from a custom terminal tab", function()
    local file = vim.fn.resolve(vim.fn.tempname()) .. ".c"
    vim.fn.writefile({ "int a;", "int b;" }, file)
    tarminal.setup({
      close_on_jump = true,
      layout = function()
        vim.cmd("tabnew")
        return vim.api.nvim_get_current_win()
      end,
    })
    local first_code_win = vim.api.nvim_get_current_win()
    local first_buf = vim.api.nvim_win_get_buf(first_code_win)
    tarminal.exec("echo " .. vim.fn.shellescape(file .. ":2:1: error: synthetic"), true)
    local buf = find_term_buf()
    assert.is_true(wait_run_finished(buf, 1, file .. ":2:1:"))
    local term_win = term.find_win_for_buf(buf)
    local term_tab = vim.api.nvim_get_current_tabpage()
    vim.cmd("aboveleft new")
    local local_code_win = vim.api.nvim_get_current_win()
    vim.api.nvim_set_current_win(term_win)
    for row, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
      if vim.startswith(vim.trim(line), file .. ":2:1:") then
        vim.api.nvim_win_set_cursor(term_win, { row, 0 })
        break
      end
    end
    tarminal.jump_to_error()
    vim.fn.delete(file)
    assert.equals(term_tab, vim.api.nvim_get_current_tabpage())
    assert.equals(local_code_win, vim.api.nvim_get_current_win())
    assert.same({ 2, 0 }, vim.api.nvim_win_get_cursor(0))
    assert.equals(first_buf, vim.api.nvim_win_get_buf(first_code_win))
    assert.is_false(vim.api.nvim_win_is_valid(term_win))
  end)

  it("automatically compiles and runs compiler-based runners", function()
    tarminal.setup({ time_runs = false, runners = { c = "clang -Wpedantic -Wall" } })
    local build = run.build_runner_command
    local command = build({
      file = "/tmp/example.c",
      stem = "example",
      dir = "/tmp",
      ft = "c",
    })
    assert.equals("clang -Wpedantic -Wall '/tmp/example.c' -o 'example' && ./'example'", command)
  end)

  it("appends the file to interpreted runners", function()
    tarminal.setup({ time_runs = false })
    local build = run.build_runner_command
    local ctx = { file = "/tmp/example.py", stem = "example", dir = "/tmp", ft = "python" }
    assert.equals("python '/tmp/example.py'", build(ctx))
  end)

  it("times runs only when a time binary is installed", function()
    tarminal.setup({ time_runs = true })
    local build = run.build_runner_command
    local py = { file = "/tmp/example.py", stem = "example", dir = "/tmp", ft = "python" }
    local c = { file = "/tmp/example.c", stem = "example", dir = "/tmp", ft = "c" }

    if vim.fn.executable("time") == 1 then
      assert.equals("time python '/tmp/example.py'", build(py))
      -- for a compile chain only the produced binary is timed
      assert.equals("cc '/tmp/example.c' -o 'example' && time ./'example'", build(c))
    else
      -- no binary so the prefix is skipped and any POSIX shell can run this
      assert.equals("python '/tmp/example.py'", build(py))
      assert.equals("cc '/tmp/example.c' -o 'example' && ./'example'", build(c))
    end
  end)

  it("does not overwrite an extensionless source file when compiling", function()
    tarminal.setup({ time_runs = false })
    local build = run.build_runner_command
    local command = build({ file = "/tmp/prog", stem = "prog", dir = "/tmp", ft = "c" })
    assert.equals("cc '/tmp/prog' -o 'prog.out' && ./'prog.out'", command)
  end)

  it("builds and runs the binary when a table runner sets run_binary", function()
    tarminal.setup({
      time_runs = false,
      runners = { zig = { cmd = "zig build-exe", run_binary = true } },
    })
    local build = run.build_runner_command
    local command = build({
      file = "/tmp/example.zig",
      stem = "example",
      dir = "/tmp",
      ft = "zig",
    })
    assert.equals("zig build-exe '/tmp/example.zig' -o 'example' && ./'example'", command)
  end)

  it("runs the file directly when a table runner sets run_binary = false", function()
    tarminal.setup({
      time_runs = false,
      runners = { c = { cmd = "cc", run_binary = false } },
    })
    local build = run.build_runner_command
    local ctx = { file = "/tmp/example.c", stem = "example", dir = "/tmp", ft = "c" }
    assert.equals("cc '/tmp/example.c'", build(ctx))
  end)

  it("infers running the binary by name for a table runner without a run_binary flag", function()
    tarminal.setup({ time_runs = false, runners = { c = { cmd = "clang -Wall" } } })
    local build = run.build_runner_command
    local ctx = { file = "/tmp/example.c", stem = "example", dir = "/tmp", ft = "c" }
    assert.equals("clang -Wall '/tmp/example.c' -o 'example' && ./'example'", build(ctx))
  end)

  it("appends a runner's args after the file", function()
    tarminal.setup({ time_runs = false })
    local build = run.build_runner_command
    -- the bundled odin runner is `odin run <file> -file`
    local ctx = { file = "/tmp/example.odin", stem = "example", dir = "/tmp", ft = "odin" }
    assert.equals("odin run '/tmp/example.odin' -file", build(ctx))
  end)

  it("places args after the source in a compiling runner", function()
    tarminal.setup({
      time_runs = false,
      runners = { c = { cmd = "cc", args = "-lm", run_binary = true } },
    })
    local build = run.build_runner_command
    local ctx = { file = "/tmp/example.c", stem = "example", dir = "/tmp", ft = "c" }
    assert.equals("cc '/tmp/example.c' -lm -o 'example' && ./'example'", build(ctx))
  end)

  it("recognizes compiler paths and versioned compiler names", function()
    local build = run.build_runner_command
    local ctx = { file = "/tmp/example.c", stem = "example", dir = "/tmp", ft = "c" }

    tarminal.setup({ time_runs = false, runners = { c = "/usr/bin/clang-17 -Wall" } })
    assert.equals("/usr/bin/clang-17 -Wall '/tmp/example.c' -o 'example' && ./'example'", build(ctx))
  end)

  local function project(files)
    local root = vim.fn.resolve(vim.fn.tempname())
    vim.fn.mkdir(root .. "/src/deep", "p")
    for _, f in ipairs(files) do
      vim.fn.writefile({}, root .. "/" .. f)
    end
    return root, { file = root .. "/src/deep/main.rs", stem = "main", dir = root .. "/src/deep", ft = "rust" }
  end

  it("runs the project runner from the root its marker names", function()
    local root, ctx = project({ "Cargo.toml" })
    tarminal.setup()
    assert.same({ "cargo run", root }, { run.resolve_run(ctx) })

    ctx.ft = "python"
    ctx.file = root .. "/src/deep/main.py"
    assert.same({ "python '" .. ctx.file .. "'", ctx.dir }, { run.resolve_run(ctx) })
    vim.fn.delete(root, "rf")
  end)

  it("runs a cargo example or extra binary by its name", function()
    local root = project({ "Cargo.toml" })
    vim.fn.mkdir(root .. "/examples/multi", "p")
    vim.fn.mkdir(root .. "/src/bin", "p")
    tarminal.setup({ time_runs = false })
    local function cmd_for(rel)
      local file = root .. "/" .. rel
      return (run.resolve_run({ file = file, stem = vim.fn.fnamemodify(file, ":t:r"), dir = "", ft = "rust" }))
    end
    assert.equals("cargo run --example 'demo'", cmd_for("examples/demo.rs"))
    assert.equals("cargo run --example 'multi'", cmd_for("examples/multi/main.rs"))
    assert.equals("cargo run --bin 'tool'", cmd_for("src/bin/tool.rs"))
    assert.equals("cargo run", cmd_for("src/main.rs"))
    vim.fn.delete(root, "rf")
  end)

  it("skips a project runner whose function returns nothing", function()
    local root, ctx = project({ "Makefile" })
    tarminal.setup({
      time_runs = false,
      project_runners = {
        { marker = "Makefile", cmd = function() end },
        {
          marker = "Makefile",
          cmd = function(c, r)
            return "make " .. c.stem .. " # " .. r
          end,
        },
      },
    })
    assert.same({ "make main # " .. root, root }, { run.resolve_run(ctx) })
    vim.fn.delete(root, "rf")
  end)

  it("times project runners and runner functions too", function()
    local root, ctx = project({ "Cargo.toml" })
    tarminal.setup({ time_runs = true })
    local prefix = vim.fn.executable("time") == 1 and "time " or ""
    assert.equals(prefix .. "cargo run", (run.resolve_run(ctx)))
    tarminal.setup({
      time_runs = true,
      project_runners = false,
      runners = {
        rust = function()
          return "cargo test"
        end,
      },
    })
    assert.equals(prefix .. "cargo test", (run.resolve_run(ctx)))
    vim.fn.delete(root, "rf")
  end)

  it("tries user project runners first and drops them all with false", function()
    local root, ctx = project({ "Cargo.toml", "Makefile" })
    tarminal.setup({ project_runners = { { marker = "Makefile", cmd = "make run" } } })
    assert.same({ "make run", root }, { run.resolve_run(ctx) })

    tarminal.setup({ project_runners = false })
    assert.same({ "rustc '" .. ctx.file .. "' -o 'main' && ./'main'", ctx.dir }, { run.resolve_run(ctx) })
    vim.fn.delete(root, "rf")
  end)

  it("lets a runner function build the command and pick the dir", function()
    local seen
    tarminal.setup({
      project_runners = false,
      runners = {
        rust = function(ctx)
          seen = vim.deepcopy(ctx)
          ctx.file = "/elsewhere.rs"
          return "cargo test " .. ctx.stem, "/somewhere"
        end,
        python = function()
          return "pytest"
        end,
      },
    })
    local ctx = { file = "/tmp/x/main.rs", stem = "main", dir = "/tmp/x", ft = "rust" }
    assert.same({ "cargo test main", "/somewhere" }, { run.resolve_run(ctx) })
    assert.same(ctx, seen)
    assert.equals("/tmp/x/main.rs", ctx.file)
    ctx.ft = "python"
    assert.same({ "pytest", "/tmp/x" }, { run.resolve_run(ctx) })
  end)

  it("runs a named file with its configured runner", function()
    local file = vim.fn.tempname() .. ".lua"
    vim.fn.writefile({ "print('ok')" }, file)
    vim.cmd("edit " .. vim.fn.fnameescape(file))
    vim.bo.filetype = "lua"
    tarminal.setup({ park_on_error = false, follow_run = "none", runners = { lua = "true" } })

    tarminal.run()

    local term_buf = find_term_buf()
    vim.fn.delete(file)
    assert.is_not_nil(term_buf)
    assert.equals(vim.fn.fnamemodify(file, ":h"), vim.b[term_buf].term_cwd)
  end)

  local function on_done()
    local got = {}
    local id = vim.api.nvim_create_autocmd("User", {
      pattern = "TarminalRunDone",
      callback = function(ev)
        got.data = ev.data
      end,
    })
    return function()
      local ok = vim.wait(8000, function()
        return got.data ~= nil
      end, 20)
      vim.api.nvim_del_autocmd(id)
      assert.is_true(ok)
      return got.data
    end
  end

  it("emits open start and done events around a run", function()
    local events = {}
    local group = vim.api.nvim_create_augroup("tarminal-test-events", { clear = true })
    vim.api.nvim_create_autocmd("User", {
      group = group,
      pattern = { "TarminalOpen", "TarminalRunStart", "TarminalRunDone" },
      callback = function(ev)
        events[#events + 1] = { name = ev.match, data = ev.data, is_shell = vim.b[ev.data.buf].is_shell }
      end,
    })
    local file = vim.fn.tempname() .. ".sh"
    vim.fn.writefile({ "exit 3" }, file)
    vim.cmd("edit " .. vim.fn.fnameescape(file))
    vim.bo.filetype = "sh"
    tarminal.setup({ park_on_error = false, follow_run = "none", runners = { sh = "sh" } })

    tarminal.run()
    local done = vim.wait(8000, function()
      return #events == 3
    end, 20)
    vim.api.nvim_del_augroup_by_id(group)
    vim.fn.delete(file)

    assert.is_true(done)
    local term_buf = find_term_buf()
    assert.same({ buf = term_buf, kind = "shell" }, events[1].data)
    assert.is_true(events[1].is_shell)
    assert.equals("TarminalRunStart", events[2].name)
    assert.equals("TarminalRunDone", events[3].name)
    local data = events[3].data
    assert.equals(term_buf, data.buf)
    assert.equals(vim.fn.fnamemodify(file, ":h"), data.dir)
    assert.is_truthy(data.cmd:find("sh ", 1, true))
    assert.is_nil(data.code)
  end)

  it("holds the done event until the command gives the prompt back", function()
    local wait = on_done()
    tarminal.setup({ park_on_error = false, follow_run = "none" })
    tarminal.exec("sleep 1", true)
    local data = wait()
    assert.is_true(data.duration >= 900)
  end)

  it("reports a run still pending when the next one starts", function()
    local done = {}
    local id = vim.api.nvim_create_autocmd("User", {
      pattern = "TarminalRunDone",
      callback = function(ev)
        done[#done + 1] = ev.data.cmd
      end,
    })
    tarminal.setup({ park_on_error = false, follow_run = "none" })
    tarminal.exec("echo one", true)
    local term_buf = find_term_buf()
    assert.is_true(wait_run_finished(term_buf, 1, "one"))
    tarminal.exec("echo two", true)
    vim.wait(8000, function()
      return #done == 2
    end, 20)
    vim.api.nvim_del_autocmd(id)
    assert.same({ "echo one", "echo two" }, done)
  end)

  it("keeps running when an event handler errors", function()
    local id = vim.api.nvim_create_autocmd("User", {
      pattern = "TarminalRunStart",
      callback = function()
        error("broken handler")
      end,
    })
    local wait = on_done()
    tarminal.setup({ park_on_error = false, follow_run = "focus" })
    local code_win = vim.api.nvim_get_current_win()
    tarminal.exec("true", true)
    vim.api.nvim_del_autocmd(id)
    assert.is_not.equals(code_win, vim.api.nvim_get_current_win())
    assert.equals("true", wait().cmd)
  end)

  it("takes the exit status from a prompt that reports OSC 133", function()
    local wait = on_done()
    tarminal.setup({ park_on_error = false, follow_run = "none" })
    tarminal.exec([[printf '\033]133;C\007'; sleep 0.3; printf '\033]133;D;4\007']], true)
    assert.equals(4, wait().code)
  end)

  it("aborts the run when the file cannot be written", function()
    local file = vim.fn.tempname() .. ".lua"
    vim.fn.writefile({ "print('ok')" }, file)
    vim.cmd("edit " .. vim.fn.fnameescape(file))
    vim.bo.filetype = "lua"
    tarminal.setup({ park_on_error = false, follow_run = "none", runners = { lua = "true" } })

    -- unsaved edits in a readonly buffer make update fail and the run
    -- must not silently execute the stale on-disk version
    vim.api.nvim_buf_set_lines(0, -1, -1, false, { "print('edited')" })
    vim.bo.readonly = true
    local before = tarminal._run_id

    tarminal.run()

    vim.bo.readonly = false
    vim.fn.delete(file)
    assert.equals(before, tarminal._run_id)
  end)

  it("saves the edited source before a re-run from the terminal", function()
    local file = vim.fn.tempname() .. ".lua"
    vim.fn.writefile({ "print('ok')" }, file)
    vim.cmd("edit " .. vim.fn.fnameescape(file))
    vim.bo.filetype = "lua"
    tarminal.setup({ banner = true, park_on_error = false, follow_run = "none", runners = { lua = "true" } })

    tarminal.run()
    local src = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_lines(src, -1, -1, false, { "print('edited')" })
    assert.is_true(vim.bo[src].modified)

    -- re-run from inside the terminal window
    local term_win
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if vim.bo[vim.api.nvim_win_get_buf(win)].filetype == "tarminal" then
        term_win = win
      end
    end
    assert.is_not_nil(term_win)
    assert.is_true(wait_run_finished(vim.api.nvim_win_get_buf(term_win), 1))
    vim.api.nvim_set_current_win(term_win)
    tarminal.run()

    local saved = not vim.bo[src].modified
    vim.fn.delete(file)
    assert.is_true(saved)
  end)

  it("runs without saving when save is none", function()
    local file = vim.fn.tempname() .. ".lua"
    vim.fn.writefile({ "print('ok')" }, file)
    vim.cmd("edit " .. vim.fn.fnameescape(file))
    vim.bo.filetype = "lua"
    tarminal.setup({ save = "none", park_on_error = false, follow_run = "none", runners = { lua = "true" } })

    local src = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_lines(src, -1, -1, false, { "print('edited')" })
    local before = tarminal._run_id

    tarminal.run()

    local still_modified = vim.bo[src].modified
    local ran = tarminal._run_id == before + 1
    vim.fn.delete(file)
    -- the run goes through against the on-disk version with the buffer untouched
    assert.is_true(ran)
    assert.is_true(still_modified)
  end)

  it("does not abort an unwritable run when save is none", function()
    local file = vim.fn.tempname() .. ".lua"
    vim.fn.writefile({ "print('ok')" }, file)
    vim.cmd("edit " .. vim.fn.fnameescape(file))
    vim.bo.filetype = "lua"
    tarminal.setup({ save = "none", park_on_error = false, follow_run = "none", runners = { lua = "true" } })

    -- the readonly buffer that aborts a saving run is never
    -- written here so there is nothing to fail on
    vim.api.nvim_buf_set_lines(0, -1, -1, false, { "print('edited')" })
    vim.bo.readonly = true
    local before = tarminal._run_id

    tarminal.run()

    vim.bo.readonly = false
    vim.fn.delete(file)
    assert.equals(before + 1, tarminal._run_id)
  end)

  -- a run from file `a` with file `b` and an unnamed scratch buffer edited
  local function run_with_edits(save, readonly_b)
    local a, b = vim.fn.tempname() .. ".lua", vim.fn.tempname() .. ".lua"
    vim.fn.writefile({ "print('a')" }, a)
    vim.fn.writefile({ "print('b')" }, b)
    vim.cmd("enew")
    local scratch = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_lines(scratch, 0, -1, false, { "scratch" })
    vim.cmd("edit " .. vim.fn.fnameescape(b))
    local b_buf = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_lines(b_buf, -1, -1, false, { "print('edited')" })
    vim.bo[b_buf].readonly = readonly_b or false
    vim.cmd("edit " .. vim.fn.fnameescape(a))
    vim.bo.filetype = "lua"
    local a_buf = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_lines(a_buf, -1, -1, false, { "print('edited')" })
    tarminal.setup({ save = save, park_on_error = false, follow_run = "none", runners = { lua = "true" } })

    local before = tarminal._run_id
    tarminal.run()

    local got = {
      ran = tarminal._run_id == before + 1,
      a = vim.bo[a_buf].modified,
      b = vim.bo[b_buf].modified,
      scratch = vim.bo[scratch].modified,
    }
    for _, buf in ipairs({ a_buf, b_buf, scratch }) do
      vim.bo[buf].readonly = false
      vim.bo[buf].modified = false
    end
    vim.fn.delete(a)
    vim.fn.delete(b)
    return got
  end

  it("save = current writes only the file a run builds from", function()
    local got = run_with_edits("current")
    assert.same({ ran = true, a = false, b = true, scratch = true }, got)
  end)

  it("save = all writes every modified file buffer and skips unnamed ones", function()
    local got = run_with_edits("all")
    assert.same({ ran = true, a = false, b = false, scratch = true }, got)
  end)

  it("save = all aborts the run when a buffer cannot be written", function()
    local got = run_with_edits("all", true)
    assert.is_false(got.ran)
    assert.is_true(got.b)
  end)

  it("refuses to run while the terminal is busy with a command", function()
    -- foreground-job detection needs a shell with job control
    -- a plain POSIX sh runs children in its own process group where the
    -- busy guard degrades to a no-op
    -- so pin bash rather than inherit $SHELL
    local bash = "bash"
    if vim.fn.executable(bash) == 0 then
      return
    end
    local file = vim.fn.tempname() .. ".lua"
    vim.fn.writefile({ "print('ok')" }, file)
    -- a runner that keeps the shell's foreground occupied
    -- generously long so it still runs when the second run() is attempted
    -- even on a slow CI runner
    -- after_each kills the shell well before it expires
    local script = vim.fn.tempname() .. ".sh"
    vim.fn.writefile({ "sleep 30" }, script)
    vim.cmd("edit " .. vim.fn.fnameescape(file))
    vim.bo.filetype = "lua"
    tarminal.setup({
      park_on_error = false,
      follow_run = "none",
      shell = bash,
      runners = { lua = "sh " .. script },
    })

    tarminal.run()
    local first_id = tarminal._run_id

    local term_buf = find_term_buf()
    assert.is_not_nil(term_buf)
    local term_busy = platform.term_busy
    local busy = vim.wait(8000, function()
      return term_busy(term_buf) == true
    end, 50)
    assert.is_true(busy)

    tarminal.run()
    assert.equals(first_id, tarminal._run_id)
    vim.fn.delete(file)
    vim.fn.delete(script)
  end)

  for _, state in ipairs({ "fresh", "idle" }) do
    it("refuses a second run right after the first with a " .. state .. " shell", function()
      if vim.fn.executable("bash") == 0 then
        return
      end
      tarminal.setup({ clear_run = false, park_on_error = false, follow_run = "none", shell = "bash" })
      if state == "idle" then
        tarminal.exec("echo tarminal_warm", true)
        assert.is_true(wait_run_finished(find_term_buf(), 1, "tarminal_warm"))
      end
      local warned
      local orig = vim.notify
      vim.notify = function(msg) ---@diagnostic disable-line: duplicate-set-field
        warned = msg
      end
      tarminal.exec("sleep 0.2; echo tarminal_first", true)
      local first_id = tarminal._run_id
      tarminal.exec("echo tarminal_second", true)
      vim.notify = orig
      assert.equals(first_id, tarminal._run_id)
      assert.is_truthy(warned and warned:find("busy", 1, true))
      local term_buf = find_term_buf()
      assert.is_true(vim.wait(8000, function()
        return helpers.output_count(term_buf, "tarminal_first") == 1
      end, 20))
      assert.equals(0, helpers.output_count(term_buf, "tarminal_second"))
    end)
  end

  it("drops input typed at the prompt before sending a run", function()
    -- both the busy probe and ^C line editing need a job-control shell
    if vim.fn.executable("bash") == 0 then
      return
    end
    local marker = vim.fn.tempname()
    local file = vim.fn.tempname() .. ".lua"
    vim.fn.writefile({ "print('ok')" }, file)
    vim.cmd("edit " .. vim.fn.fnameescape(file))
    vim.bo.filetype = "lua"
    tarminal.setup({
      banner = true,
      clear_run = false, -- keep both banners in the buffer
      park_on_error = false,
      follow_run = "none",
      shell = "bash",
      runners = { lua = "echo tarminal_ran" },
    })

    tarminal.run()
    local term_buf = find_term_buf()
    assert.is_not_nil(term_buf)
    assert.is_true(wait_run_finished(term_buf, 1, "tarminal_ran"))

    -- a half-written command left at the prompt and never entered
    term.term_send(term_buf, "echo glued > " .. marker)
    tarminal.run()
    assert.is_true(wait_run_finished(term_buf, 2, "tarminal_ran"))

    local glued = vim.fn.filereadable(marker) == 1
    vim.fn.delete(marker)
    vim.fn.delete(file)
    assert.is_false(glued)
  end)

  it("sends run commands with a history-suppressing leading space", function()
    -- a "shell" that copies its stdin to a file so the exact bytes
    -- tarminal types at the prompt can be inspected
    local out = vim.fn.tempname()
    local script = vim.fn.tempname() .. ".sh"
    vim.fn.writefile({ "trap '' INT", "exec cat > " .. out }, script)
    local file = vim.fn.tempname() .. ".lua"
    vim.fn.writefile({ "print('ok')" }, file)
    vim.cmd("edit " .. vim.fn.fnameescape(file))
    vim.bo.filetype = "lua"
    tarminal.setup({
      clear_run = false, -- keep `cd` first in the typed line
      park_on_error = false,
      follow_run = "none",
      shell = "sh " .. script,
      runners = { lua = "true" },
    })

    tarminal.run()

    local received = vim.wait(8000, function()
      return vim.fn.filereadable(out) == 1 and (vim.fn.readfile(out)[1] or ""):find("cd", 1, true) ~= nil
    end, 50)
    local first_line = (vim.fn.readfile(out)[1] or "")
    vim.fn.delete(out)
    vim.fn.delete(script)
    vim.fn.delete(file)
    assert.is_true(received)
    assert.equals(" cd '", first_line:sub(1, 5))
  end)

  it("kills the prompt line ahead of a run that cancels typed input", function()
    local out, script = stdin_capture_shell(true)
    local file = vim.fn.tempname() .. ".lua"
    vim.fn.writefile({ "print('ok')" }, file)
    vim.cmd("edit " .. vim.fn.fnameescape(file))
    vim.bo.filetype = "lua"
    tarminal.setup({
      banner = false,
      clear_run = false,
      mask_run = false,
      park_on_error = false,
      follow_run = "none",
      shell = "sh " .. script,
      runners = { lua = "true" },
    })

    tarminal.run()
    local first = wait_capture(out, " cd '")
    tarminal.run()
    local cancelled = wait_capture(out, "\003\005\021 cd '")
    vim.fn.delete(out)
    vim.fn.delete(script)
    vim.fn.delete(file)
    assert.is_true(first)
    assert.is_true(cancelled)
  end)

  it("does not pad bannered runs with blank terminal lines", function()
    local out, script = stdin_capture_shell()
    local file = vim.fn.tempname() .. ".lua"
    vim.fn.writefile({ "print('ok')" }, file)
    vim.cmd("edit " .. vim.fn.fnameescape(file))
    vim.bo.filetype = "lua"
    tarminal.setup({
      banner = true,
      clear_run = false,
      park_on_error = false,
      follow_run = "none",
      shell = "sh " .. script,
      runners = { lua = "true" },
    })

    tarminal.run()

    assert.is_true(wait_capture(out, "RUN"))
    local command = table.concat(vim.fn.readfile(out), "\n")
    vim.fn.delete(out)
    vim.fn.delete(script)
    vim.fn.delete(file)
    assert.is_nil(command:find("\\n\\n", 1, true))
    assert.is_nil(command:find("\\033[H", 1, true))
  end)

  it("wipes the screen ahead of the cd and the run command by default", function()
    local out, script = stdin_capture_shell()
    local file = vim.fn.tempname() .. ".lua"
    vim.fn.writefile({ "print('ok')" }, file)
    vim.cmd("edit " .. vim.fn.fnameescape(file))
    vim.bo.filetype = "lua"
    tarminal.setup({
      park_on_error = false,
      follow_run = "none",
      shell = "sh " .. script,
      runners = { lua = "true" },
    })

    tarminal.run()

    assert.is_true(wait_capture(out, "cd "))
    local command = table.concat(vim.fn.readfile(out), "\n")
    vim.fn.delete(out)
    vim.fn.delete(script)
    vim.fn.delete(file)
    -- the wipe runs first so neither the cd nor the run command survives it
    local wipe = command:find("\\033[3J", 1, true)
    assert.is_not_nil(wipe)
    assert.is_true(wipe < command:find("cd ", 1, true))
  end)

  it("exec expands % against the current file", function()
    local out, script = stdin_capture_shell()
    local file = vim.fn.tempname() .. ".lua"
    vim.fn.writefile({ "print('ok')" }, file)
    vim.cmd("edit " .. vim.fn.fnameescape(file))
    tarminal.setup({ banner = false, park_on_error = false, follow_run = "none", shell = "sh " .. script })

    -- the shape the :Tarminal command dispatcher passes with raw .args
    -- plus the pre-tokenized .fargs
    tarminal.exec({ args = "exec echo %", fargs = { "exec", "echo", "%" } })

    local received = wait_capture(out, "echo " .. file)
    vim.fn.delete(out)
    vim.fn.delete(script)
    vim.fn.delete(file)
    assert.is_true(received)
  end)

  it("exec preserves shell quoting from the raw command line", function()
    local out, script = stdin_capture_shell()
    tarminal.setup({ banner = false, park_on_error = false, follow_run = "none", shell = "sh " .. script })

    -- .fargs would collapse the quotes to `echo a  b` with two args and
    -- lost spacing while .args keeps the literal command
    tarminal.exec({ args = "exec echo 'a  b'", fargs = { "exec", "echo", "a  b" } })

    local received = wait_capture(out, "echo 'a  b'")
    vim.fn.delete(out)
    vim.fn.delete(script)
    assert.is_true(received)
  end)

  it("exec prompts pre-filled with the last command", function()
    local out, script = stdin_capture_shell()
    local file = vim.fn.tempname() .. ".lua"
    vim.fn.writefile({ "print('ok')" }, file)
    vim.cmd("edit " .. vim.fn.fnameescape(file))
    tarminal.setup({ banner = false, park_on_error = false, follow_run = "none", shell = "sh " .. script })

    tarminal.exec("echo first_exec")
    assert.is_true(wait_capture(out, "echo first_exec"))

    local seen_default
    local orig = vim.ui.input
    vim.ui.input = function(opts, on_confirm) ---@diagnostic disable-line: duplicate-set-field
      seen_default = opts.default
      on_confirm(nil) -- cancel
    end
    tarminal.exec()
    vim.ui.input = orig

    vim.fn.delete(out)
    vim.fn.delete(script)
    vim.fn.delete(file)
    assert.equals("echo first_exec", seen_default)
  end)

  it("exec from a non-file buffer prompts and reruns the expanded command verbatim", function()
    local out, script = stdin_capture_shell()
    local file = vim.fn.tempname() .. ".lua"
    vim.fn.writefile({ "print('ok')" }, file)
    vim.cmd("edit " .. vim.fn.fnameescape(file))
    tarminal.setup({ banner = false, park_on_error = false, follow_run = "none", shell = "sh " .. script })

    tarminal.exec("echo ran %")
    local expanded = "echo ran " .. file
    assert.is_true(wait_capture(out, expanded))

    -- focus the terminal window (a non-file buffer)
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if vim.bo[vim.api.nvim_win_get_buf(win)].filetype == "tarminal" then
        vim.api.nvim_set_current_win(win)
      end
    end

    -- a bare exec still prompts pre-filled with the expanded command
    -- accepting it must resend verbatim and not re-expand % against the
    -- terminal buffer which would send `echo ran <terminal name>`
    local seen_default
    local orig = vim.ui.input
    vim.ui.input = function(opts, on_confirm) ---@diagnostic disable-line: duplicate-set-field
      seen_default = opts.default
      on_confirm(opts.default)
    end
    tarminal.exec()
    vim.ui.input = orig
    assert.equals(expanded, seen_default)

    local resent = vim.wait(8000, function()
      local text = table.concat(vim.fn.readfile(out), "\n")
      local _, count = text:gsub(vim.pesc(expanded), "")
      return count >= 2
    end, 50)
    vim.fn.delete(out)
    vim.fn.delete(script)
    vim.fn.delete(file)
    assert.is_true(resent)
  end)

  it("exec reruns the accepted last command in the directory it first ran in", function()
    local out, script = stdin_capture_shell()
    local cwd = vim.fn.getcwd()
    local first, second = vim.fn.tempname(), vim.fn.tempname()
    vim.fn.mkdir(first, "p")
    vim.fn.mkdir(second, "p")
    tarminal.setup({ banner = false, park_on_error = false, follow_run = "none", shell = "sh " .. script })

    vim.cmd.cd(first)
    local first_cd = "cd '" .. vim.fn.getcwd() .. "'"
    tarminal.exec("echo where")
    assert.is_true(wait_capture(out, first_cd))

    -- accepting the prefilled command keeps its directory
    -- an edited one runs where you are now
    vim.cmd.cd(second)
    local second_dir = vim.fn.getcwd()
    local second_cd = "cd '" .. second_dir .. "'"
    local answer
    local orig = vim.ui.input
    vim.ui.input = function(opts, on_confirm) ---@diagnostic disable-line: duplicate-set-field
      on_confirm(answer or opts.default)
    end
    tarminal.exec()
    local kept = vim.wait(8000, function()
      local _, count = table.concat(vim.fn.readfile(out), "\n"):gsub(vim.pesc(first_cd), "")
      return count >= 2
    end, 50)
    answer = "echo elsewhere"
    tarminal.exec()
    vim.ui.input = orig
    local moved = wait_capture(out, second_cd)

    vim.cmd.cd(cwd)
    vim.fn.delete(out)
    vim.fn.delete(script)
    assert.is_true(kept)
    assert.is_true(moved)
    assert.equals(second_dir, tarminal._last_exec_dir)
  end)

  it("rerun warns when nothing ran yet", function()
    require("tarminal.state")._last_cmd = nil
    local warned
    local orig = vim.notify
    vim.notify = function(msg) ---@diagnostic disable-line: duplicate-set-field
      warned = msg
    end
    local before = tarminal._run_id
    tarminal.rerun()
    vim.notify = orig
    assert.equals("Nothing to rerun", warned)
    assert.equals(before, tarminal._run_id)
  end)

  it("rerun repeats the last exec as sent and where it ran", function()
    local out, script = stdin_capture_shell()
    local cwd = vim.fn.getcwd()
    local first, second = vim.fn.tempname(), vim.fn.tempname()
    vim.fn.mkdir(first, "p")
    vim.fn.mkdir(second, "p")
    local file = vim.fn.tempname() .. ".lua"
    vim.fn.writefile({ "print('ok')" }, file)
    vim.cmd("edit " .. vim.fn.fnameescape(file))
    tarminal.setup({ banner = false, park_on_error = false, follow_run = "none", shell = "sh " .. script })

    vim.cmd.cd(first)
    local first_cd = "cd '" .. vim.fn.getcwd() .. "'"
    -- after the cd % can name the file through a resolved symlink
    -- (macOS /var -> /private/var) so take what exec itself expands
    local expanded = vim.fn.expandcmd("echo ran %")
    tarminal.exec("echo ran %")
    assert.is_true(wait_capture(out, expanded))

    -- from elsewhere % must not re-expand and the cd must not follow
    -- an edited current buffer is saved like exec saves it
    vim.cmd.cd(second)
    local other = vim.fn.tempname() .. ".lua"
    vim.fn.writefile({ "print('other')" }, other)
    vim.cmd("edit " .. vim.fn.fnameescape(other))
    vim.api.nvim_buf_set_lines(0, -1, -1, false, { "print('edited')" })
    tarminal.rerun()
    local saved = not vim.bo.modified

    local function count(needle)
      local _, n = table.concat(vim.fn.readfile(out), "\n"):gsub(vim.pesc(needle), "")
      return n
    end
    -- each line carries the command twice in its shown echo and itself
    local resent = vim.wait(8000, function()
      return count(first_cd) >= 2
    end, 50)
    local sends = count(expanded)

    vim.cmd.cd(cwd)
    vim.fn.delete(out)
    vim.fn.delete(script)
    vim.fn.delete(file)
    vim.fn.delete(other)
    assert.is_true(saved)
    assert.is_true(resent)
    assert.equals(4, sends)
  end)

  it("rerun repeats the last run from another file and saves its source", function()
    local out, script = stdin_capture_shell()
    local file = vim.fn.tempname() .. ".lua"
    vim.fn.writefile({ "print('ok')" }, file)
    vim.cmd("edit " .. vim.fn.fnameescape(file))
    vim.bo.filetype = "lua"
    local src = vim.api.nvim_get_current_buf()
    tarminal.setup({
      banner = false,
      park_on_error = false,
      follow_run = "none",
      shell = "sh " .. script,
      runners = { lua = "echo luarun" },
    })

    tarminal.run()
    local sent = "echo luarun '" .. file .. "'"
    assert.is_true(wait_capture(out, sent))

    -- a code buffer of its own does not take over what rerun runs
    local other = vim.fn.tempname() .. ".lua"
    vim.fn.writefile({ "print('other')" }, other)
    vim.cmd("edit " .. vim.fn.fnameescape(other))
    vim.bo.filetype = "lua"
    vim.api.nvim_buf_set_lines(src, -1, -1, false, { "print('edited')" })
    tarminal.rerun()
    local saved = not vim.bo[src].modified

    local resent = vim.wait(8000, function()
      local _, n = table.concat(vim.fn.readfile(out), "\n"):gsub(vim.pesc(sent), "")
      return n >= 2
    end, 50)
    local text = table.concat(vim.fn.readfile(out), "\n")

    vim.fn.delete(out)
    vim.fn.delete(script)
    vim.fn.delete(file)
    vim.fn.delete(other)
    assert.is_true(saved)
    assert.is_true(resent)
    assert.is_nil(text:find(other, 1, true))
  end)

  it("rerun repeats an exec that came after a run", function()
    local file = vim.fn.tempname() .. ".lua"
    vim.fn.writefile({ "print('ok')" }, file)
    vim.cmd("edit " .. vim.fn.fnameescape(file))
    vim.bo.filetype = "lua"
    tarminal.setup({ park_on_error = false, follow_run = "none", runners = { lua = "true" } })

    tarminal.run()
    assert.equals(file, tarminal._last_cmd.file)
    local term_buf = find_term_buf()
    assert.is_true(wait_run_finished(term_buf, 1))
    tarminal.exec("echo after")

    local last = tarminal._last_cmd
    vim.fn.delete(file)
    assert.equals("echo after", last.cmd)
    assert.is_nil(last.file)
  end)

  it("prints no banner when banner = false", function()
    local file = vim.fn.tempname() .. ".lua"
    vim.fn.writefile({ "print('ok')" }, file)
    vim.cmd("edit " .. vim.fn.fnameescape(file))
    vim.bo.filetype = "lua"
    tarminal.setup({
      banner = false,
      park_on_error = false,
      follow_run = "none",
      time_runs = false,
      runners = { lua = "echo tarminal_ran; true" },
    })

    tarminal.run()
    local term_buf = find_term_buf()
    assert.is_not_nil(term_buf)

    -- the runner's own output is printed after any banner would have been
    local ran = vim.wait(8000, function()
      for _, l in ipairs(vim.api.nvim_buf_get_lines(term_buf, 0, -1, false)) do
        if l:find("tarminal_ran", 1, true) then
          return true
        end
      end
      return false
    end, 50)
    vim.fn.delete(file)
    assert.is_true(ran)
    for _, l in ipairs(vim.api.nvim_buf_get_lines(term_buf, 0, -1, false)) do
      assert.is_falsy(l:match("^====="))
    end
  end)

  it("keeps previous runs scrollable in the terminal", function()
    local file = vim.fn.tempname() .. ".lua"
    vim.fn.writefile({ "print('ok')" }, file)
    vim.cmd("edit " .. vim.fn.fnameescape(file))
    vim.bo.filetype = "lua"
    tarminal.setup({
      banner = true,
      clear_run = false,
      park_on_error = false,
      follow_run = "none",
      runners = { lua = "true" },
    })

    local term_buf

    tarminal.run()
    term_buf = find_term_buf()
    assert.is_not_nil(term_buf)
    assert.is_true(wait_run_finished(term_buf, 1))
    local first = banner_rows(term_buf)[1]

    tarminal.run()
    assert.is_true(vim.wait(4000, function()
      return #banner_rows(term_buf) == 2
    end, 50))
    -- the first run remains in the buffer while the window is scrolled to
    -- the second banner with no terminal output padding the viewport
    assert.equals(first, banner_rows(term_buf)[1])
    local find_win_for_buf = term.find_win_for_buf
    local term_win = find_win_for_buf(term_buf)
    assert.is_true(vim.wait(4000, function()
      return vim.api.nvim_win_call(term_win, function()
        return vim.fn.winsaveview().topline == banner_rows(term_buf)[2]
      end)
    end, 50))
    vim.fn.delete(file)
  end)

  it("wipes prior runs from the buffer when clear_run is set", function()
    local file = vim.fn.tempname() .. ".lua"
    vim.fn.writefile({ "print('ok')" }, file)
    vim.cmd("edit " .. vim.fn.fnameescape(file))
    vim.bo.filetype = "lua"
    -- the banner alone cannot tell the two runs apart so each run prints
    -- its own marker instead
    local opts = {
      banner = true,
      clear_run = true,
      park_on_error = false,
      follow_run = "none",
      time_runs = false,
      runners = { lua = "echo tarminal_first" },
    }
    tarminal.setup(opts)

    local term_buf
    local function printed(marker)
      for _, l in ipairs(vim.api.nvim_buf_get_lines(term_buf, 0, -1, false)) do
        if l:find(marker, 1, true) then
          return true
        end
      end
      return false
    end

    tarminal.run()
    term_buf = find_term_buf()
    assert.is_not_nil(term_buf)
    assert.is_true(wait_run_finished(term_buf, 1, "tarminal_first"))

    opts.runners.lua = "echo tarminal_second"
    tarminal.setup(opts)
    tarminal.run()
    assert.is_true(vim.wait(4000, function()
      return printed("tarminal_second")
    end, 50))
    -- the scrollback clear ran ahead of the second banner so the first is gone
    assert.is_true(vim.wait(4000, function()
      return not printed("tarminal_first") and #banner_rows(term_buf) == 1
    end, 50))
    vim.fn.delete(file)
  end)

  -- headless nvim never reaches terminal-insert "t" mode so this exercises
  -- the immediate-pin path rather than the deferred flush
  -- it guards that insert-follow still lands the banner at the window top
  it("aligns the banner to the window top in insert-follow", function()
    local file = vim.fn.tempname() .. ".lua"
    vim.fn.writefile({ "print('ok')" }, file)
    vim.cmd("edit " .. vim.fn.fnameescape(file))
    vim.bo.filetype = "lua"
    tarminal.setup({ banner = true, park_on_error = false, follow_run = "insert", runners = { lua = "true" } })

    tarminal.run()

    local term_buf = find_term_buf()
    assert.is_not_nil(term_buf)
    assert.is_true(wait_run_finished(term_buf, 1))

    local find_win_for_buf = term.find_win_for_buf
    local term_win = find_win_for_buf(term_buf)
    assert.is_true(vim.wait(4000, function()
      return vim.api.nvim_win_call(term_win, function()
        return vim.fn.winsaveview().topline == banner_rows(term_buf)[1]
      end)
    end, 50))
    vim.cmd("stopinsert")
    vim.fn.delete(file)
  end)

  it("moves the cursor to the end of a finished run", function()
    local term_buf
    local id = vim.api.nvim_create_autocmd("User", {
      pattern = "TarminalRunDone",
      callback = function(ev)
        if ev.data.cmd == "seq 1 200" then
          term_buf = ev.data.buf
        end
      end,
    })
    tarminal.setup({ park_on_error = false, follow_run = "focus" })
    tarminal.exec("seq 1 200", true)
    assert.is_true(vim.wait(8000, function()
      return term_buf ~= nil
    end, 20))
    vim.api.nvim_del_autocmd(id)
    local term_win = term.find_win_for_buf(term_buf)
    assert.equals(term.last_content_row(term_buf), vim.api.nvim_win_get_cursor(term_win)[1])
  end)

  it("keeps the cursor on the last line while a run prints", function()
    local done = false
    local id = vim.api.nvim_create_autocmd("User", {
      pattern = "TarminalRunDone",
      callback = function()
        done = true
      end,
    })
    tarminal.setup({ park_on_error = false, follow_run = "focus" })
    tarminal.exec("seq 1 100; sleep 3", true)
    local term_buf = find_term_buf()
    local function on_tail()
      local win = term.find_win_for_buf(term_buf)
      local row = term.last_content_row(term_buf)
      return win and row > 100 and vim.api.nvim_win_get_cursor(win)[1] == row
    end
    local followed = vim.wait(2500, on_tail, 20)
    local early = not done
    vim.wait(8000, function()
      return done
    end, 50)
    vim.api.nvim_del_autocmd(id)
    assert.is_true(followed)
    assert.is_true(early)
  end)

  it("shows a kept run as its command alone", function()
    local term_buf
    local id = vim.api.nvim_create_autocmd("User", {
      pattern = "TarminalRunDone",
      callback = function(ev)
        if ev.data.cmd == "echo tarminal_masked" then
          term_buf = ev.data.buf
        end
      end,
    })
    tarminal.setup({ clear_run = false, park_on_error = false, follow_run = "none" })
    tarminal.exec("echo tarminal_fresh", true)
    assert.is_true(wait_run_finished(find_term_buf(), 1, "tarminal_fresh"))
    tarminal.exec("echo tarminal_masked", true)
    assert.is_true(vim.wait(8000, function()
      return term_buf ~= nil
    end, 20))
    vim.api.nvim_del_autocmd(id)
    local text = table.concat(vim.api.nvim_buf_get_lines(term_buf, 0, -1, false), "\n")
    assert.is_nil(text:find("&& echo tarminal_masked", 1, true))
    assert.is_not_nil(text:find("$ echo tarminal_masked\n", 1, true))
  end)

  for _, shell in ipairs({ "bash", "zsh" }) do
    it("never types the run plumbing into a hooked " .. shell, function()
      if vim.fn.executable(shell) == 0 then
        return
      end
      local done = 0
      local id = vim.api.nvim_create_autocmd("User", {
        pattern = "TarminalRunDone",
        callback = function(ev)
          if ev.data.cmd:find("tarminal_hooked", 1, true) then
            done = done + 1
          end
        end,
      })
      tarminal.setup({ clear_run = false, park_on_error = false, follow_run = "none", shell = shell })
      local leaked = false
      tarminal.exec("echo tarminal_hooked", true)
      local term_buf = find_term_buf()
      vim.api.nvim_buf_attach(term_buf, false, {
        on_lines = function(_, buf, _, first, _, last)
          for _, l in ipairs(vim.api.nvim_buf_get_lines(buf, first, last, false)) do
            leaked = leaked or l:find("cd '", 1, true) ~= nil or l:find("&&", 1, true) ~= nil
          end
        end,
      })
      assert.is_true(vim.wait(8000, function()
        return done == 1
      end, 20))
      tarminal.exec("echo tarminal_hooked", true)
      assert.is_true(vim.wait(8000, function()
        return done == 2
      end, 20))
      vim.api.nvim_del_autocmd(id)
      assert.is_true(vim.b[term_buf].run_hook)
      assert.is_false(leaked)
      assert.equals(2, helpers.output_count(term_buf, "tarminal_hooked"))
    end)
  end

  -- a bash whose rc waits without a child process
  local function with_bashrc(rc, fn)
    if vim.fn.executable("bash") == 0 then
      return
    end
    local home, old_home = vim.fn.tempname(), vim.env.HOME
    vim.fn.mkdir(home, "p")
    vim.fn.system({ "mkfifo", home .. "/fifo" })
    vim.fn.writefile({ "nap() { read -t 1 <>~/fifo; }", "PS1='ready> '", rc }, home .. "/.bashrc")
    vim.env.HOME = home
    local ok, err = pcall(fn)
    vim.env.HOME = old_home
    vim.fn.delete(home, "rf")
    assert(ok, err)
  end

  it("does not report a run done before a slow shell got the command", function()
    with_bashrc("nap", function()
      local seen
      local id = vim.api.nvim_create_autocmd("User", {
        pattern = "TarminalRunDone",
        callback = function(ev)
          seen = seen or helpers.output_count(ev.data.buf, "tarminal_slow")
        end,
      })
      tarminal.setup({ clear_run = false, park_on_error = false, follow_run = "none", shell = "bash" })
      tarminal.exec("echo tarminal_slow", true)
      vim.wait(8000, function()
        return seen ~= nil
      end, 20)
      vim.api.nvim_del_autocmd(id)
      assert.equals(1, seen)
    end)
  end)

  it("keeps the last output when the next run comes before the prompt", function()
    -- only the prompt after the first run is slow or ^C would just start it over
    with_bashrc("PROMPT_COMMAND='[ $((n += 1)) = 2 ] && nap'", function()
      tarminal.setup({ clear_run = false, park_on_error = false, follow_run = "none", shell = "bash" })
      tarminal.exec("echo tarminal_first", true)
      local term_buf = find_term_buf()
      assert.is_true(wait_run_finished(term_buf, 1, "tarminal_first"))
      tarminal.exec("echo tarminal_second", true)
      assert.is_true(vim.wait(8000, function()
        return helpers.output_count(term_buf, "tarminal_second") == 1
      end, 20))
      assert.equals(1, helpers.output_count(term_buf, "tarminal_first"))
    end)
  end)

  it("shows the run command over its output with the file made relative", function()
    local file = vim.fn.tempname() .. ".lua"
    vim.fn.writefile({ "print('ok')" }, file)
    vim.cmd("edit " .. vim.fn.fnameescape(file))
    vim.bo.filetype = "lua"
    tarminal.setup({ banner = true, park_on_error = false, follow_run = "none", runners = { lua = "echo" } })

    tarminal.run()
    local term_buf = find_term_buf()
    local name = vim.fn.fnamemodify(file, ":t")
    assert.is_true(wait_run_finished(term_buf, 1, file))
    local lines = vim.api.nvim_buf_get_lines(term_buf, 0, -1, false)
    local banner = banner_rows(term_buf)[1]
    assert.equals("$ echo " .. name, lines[banner + 1])
    vim.fn.delete(file)
  end)

  it("keeps the last run when a later run has no configured runner", function()
    local file = vim.fn.tempname() .. ".lua"
    vim.fn.writefile({ "print('ok')" }, file)
    vim.cmd("edit " .. vim.fn.fnameescape(file))
    vim.bo.filetype = "lua"
    tarminal.setup({ park_on_error = false, follow_run = "none", runners = { lua = "true" } })

    tarminal.run()
    local remembered = tarminal._last_run
    assert.equals(file, remembered.file)

    -- a file whose filetype has no runner must not overwrite the last run
    local other = vim.fn.tempname() .. ".xyz"
    vim.fn.writefile({ "nothing" }, other)
    vim.cmd("edit " .. vim.fn.fnameescape(other))
    vim.bo.filetype = "xyzlang"
    tarminal.run()

    assert.equals(remembered, tarminal._last_run)
    vim.fn.delete(file)
    vim.fn.delete(other)
  end)
end)
