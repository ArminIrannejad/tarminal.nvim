# tarminal.nvim

https://github.com/user-attachments/assets/d9bab587-037f-4c39-91a1-faa53a60a678

Run the current file in a terminal split, jump straight to the errors it
prints, and send code to a REPL.

## Features

- Run the current file, any command (`:Tarminal exec`), or the last one again
- Jump to errors like `foo.c:12:5` or `File "foo.py", line 12`, step between
  them, or send them to quickfix
- Send selections and cells to a REPL per filetype
- One shared shell terminal in a split, a float, or a window of your own
- Works with your shell: only the command is typed at the prompt in bash, zsh
  and fish

## Requirements

- Neovim 0.10 or newer
- Linux (incl. WSL), macOS, or BSD

Run `:checkhealth tarminal` to check your shell, runners and REPLs.

## Install

With [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{ "ArminIrannejad/tarminal.nvim", version = "*" }
```

With `vim.pack` on Neovim 0.12 or newer:

```lua
vim.pack.add({
  { src = "https://github.com/ArminIrannejad/tarminal.nvim", version = vim.version.range("*") },
})
```

`setup()` is optional. tarminal creates no keymaps, so add your own:

```lua
local tarminal = require("tarminal")

vim.keymap.set("n", "<leader>ts", tarminal.toggle, { desc = "Toggle terminal" })
vim.keymap.set("n", "<leader>ru", tarminal.run, { desc = "Run current file" })
vim.keymap.set("n", "<leader>re", tarminal.exec, { desc = "Run command" })
vim.keymap.set("x", "<leader>ri", tarminal.send_selection, { desc = "Send selection to REPL" })
vim.keymap.set("n", "<leader>rc", tarminal.send_cell, { desc = "Send cell to REPL" })

vim.api.nvim_create_autocmd("FileType", {
  pattern = "tarminal",
  callback = function(args)
    vim.keymap.set("t", "<Esc><Esc>", [[<C-\><C-n>]], { buffer = args.buf })
    vim.keymap.set("n", "<CR>", tarminal.jump_to_error, { buffer = args.buf })
    vim.keymap.set("n", "]e", tarminal.next_error, { buffer = args.buf })
    vim.keymap.set("n", "[e", tarminal.prev_error, { buffer = args.buf })
    vim.keymap.set("n", "<C-q>", tarminal.errors_to_quickfix, { buffer = args.buf })
  end,
})
```

## Commands

| Command | |
|---|---|
| `:Tarminal toggle` | hide or bring back the terminals |
| `:Tarminal run` | save and run the current file |
| `:Tarminal exec [cmd]` | run a command, `%` expands to the file |
| `:Tarminal rerun` | repeat the last run or exec |
| `:Tarminal send_cell` | send the cell around the cursor to the REPL |
| `:'<,'>Tarminal send_selection` | send the selected lines to the REPL |
| `:Tarminal jump_to_error` | jump to the error on the current line |
| `:Tarminal next_error` / `prev_error` | move between errors |
| `:Tarminal errors_to_quickfix` | put the errors in quickfix |

## Configuration

Set only what you want to change. Runners and REPLs are per filetype:

```lua
require("tarminal").setup({
  layout = "split",            -- "split", "float", or a function
  split_position = "auto",     -- "auto", "bottom", "top", "left", "right"
  follow_run = "focus",        -- "none", "focus", "insert"
  save = "current",            -- write "none", "current" or "all" before a run
  error_threshold = 0,         -- 0 note, 1 warning, 2 error
  runners = {
    c = "clang -Wall -Wextra",
    python = function(ctx)
      local cmd = vim.fs.root(ctx.file, "uv.lock") and "uv run" or "python"
      return cmd .. " " .. vim.fn.shellescape(ctx.file)
    end,
  },
  repls = {
    python = "ipython",
    lua = "lua -i",
  },
})
```

Everything else is in `:help tarminal`: all options and their defaults
(`tarminal-setup`), layouts, project runners, error patterns, diagnostics,
events, and how the shell integration works.

## License

[MIT](./LICENSE)
