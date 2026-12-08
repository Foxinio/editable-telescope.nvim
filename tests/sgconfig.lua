-- ast-grep configuration from the Neovim config: `ast_grep.sgconfig`
-- (sgconfig.yml contents, a path, a function or false) and
-- `ast_grep.filetype_langs`.
vim.o.columns = 160
local ast_grep = require('editable-telescope.ast_grep')

local notifications = {}
local notify = vim.notify
vim.notify = function(message, level) notifications[#notifications + 1] = { message = message, level = level } end

-- Forms of the option.
assert(vim.deep_equal(ast_grep.config_args(nil, '/x'), {}))
assert(vim.deep_equal(ast_grep.config_args(false, '/x'), {}))
-- A single line naming an existing file is a path (with ~ expanded).
local home_config = vim.fn.expand('~') .. '/.editable-telescope-test-sgconfig.yml'
vim.fn.writefile({ 'languageGlobs:', '  lua: ["*.foo"]' }, home_config)
assert(vim.deep_equal(ast_grep.config_args('~/.editable-telescope-test-sgconfig.yml', '/x'), { '--config', home_config }))
vim.fn.delete(home_config)
local seen_root
assert(vim.deep_equal(ast_grep.config_args(function(root) seen_root = root return false end, '/some/root'), {}))
assert(seen_root == '/some/root')

-- A table is written once per content to the cache directory, as JSON.
local config = { languageGlobs = { lua = { '*.foo' } }, ruleDirs = {} }
local args = ast_grep.config_args(config, '/x')
assert(args[1] == '--config' and #args == 2, vim.inspect(args))
local path = args[2]
assert(path:find(vim.fn.stdpath('cache') .. '/editable-telescope/sgconfig-', 1, true) == 1, path)
local written = vim.json.decode(table.concat(vim.fn.readfile(path), '\n'))
assert(vim.deep_equal(written, { languageGlobs = { lua = { '*.foo' } } }), vim.inspect(written)) -- empty ruleDirs dropped
local mtime = vim.uv.fs_stat(path).mtime
vim.wait(20)
assert(ast_grep.config_args(vim.deepcopy(config), '/x')[2] == path, 'same content, same file')
assert(vim.deep_equal(vim.uv.fs_stat(path).mtime, mtime), 'rewritten')
assert(ast_grep.config_args({ languageGlobs = { lua = { '*.bar' } } }, '/x')[2] ~= path)
assert(#notifications == 0, vim.inspect(notifications))

-- Custom languages: paths are expanded and loading is allowed.
local custom = ast_grep.config_args({
  customLanguages = {
    one = { libraryPath = '~/parsers/one.so', extensions = { 'one' } },
    two = { libraryPath = { ['x86_64-unknown-linux-gnu'] = '$HOME/two.so' }, extensions = { 'two' } },
  },
}, '/x')
assert(custom[3] == '--custom-languages' and custom[4] == 'allow', vim.inspect(custom))
local languages = vim.json.decode(table.concat(vim.fn.readfile(custom[2]), '\n')).customLanguages
assert(languages.one.libraryPath == vim.fn.expand('~') .. '/parsers/one.so', languages.one.libraryPath)
assert(languages.two.libraryPath['x86_64-unknown-linux-gnu'] == vim.env.HOME .. '/two.so')
-- (the parsers do not exist: that is reported, see below)
notifications = {}

-- YAML text is written as is (no parsing), one file per content.
local yaml = [[
# headers are C++
languageGlobs:
  cpp: ["*.h"]
  lua:
    - "*.foo"
]]
local yaml_args = ast_grep.config_args(yaml, '/x')
assert(#yaml_args == 2 and yaml_args[2]:match('%.yml$'), vim.inspect(yaml_args))
assert(table.concat(vim.fn.readfile(yaml_args[2]), '\n') .. '\n' == yaml, 'YAML changed')
assert(ast_grep.config_args(yaml, '/x')[2] == yaml_args[2])
-- A single line that is not a file is YAML too.
local one_line = ast_grep.config_args('languageGlobs: {lua: ["*.foo"]}', '/x')
assert(one_line[2]:match('%.yml$') and vim.fn.readfile(one_line[2])[1] == 'languageGlobs: {lua: ["*.foo"]}')
-- customLanguages in YAML text also get --custom-languages allow.
local yaml_custom = ast_grep.config_args('customLanguages:\n  x:\n    libraryPath: /nonexistent/x.so\n    extensions: [x]\n', '/x')
assert(yaml_custom[3] == '--custom-languages' and yaml_custom[4] == 'allow', vim.inspect(yaml_custom))
assert(#ast_grep.config_args('# customLanguages are not used here\nlanguageGlobs: {lua: ["*.foo"]}\n', '/x') == 2)
notifications = {}

-- build() adds the config, unless --config is given in the flags.
local command = ast_grep.build({ sgconfig = config }, {})
assert(command[4] == '--config' and command[5] == path, vim.inspect(command))
for _, flags in ipairs({ { '-c', 'mine.yml' }, { '--config', 'mine.yml' }, { '--config=mine.yml' } }) do
  command = ast_grep.build({ sgconfig = config }, flags)
  assert(not vim.tbl_contains(command, path), vim.inspect(command))
end
command = ast_grep.build({ sgconfig = config, rule = function() end, lang = 'lua' }, {})
assert(command[2] == 'scan' and vim.tbl_contains(command, path), 'rule mode uses the config too')

if vim.fn.executable(ast_grep.default_command) == 0 then
  vim.notify = notify
  print('sgconfig tests passed (ast-grep checks skipped: ast-grep not installed)')
  return
end

-- A config ast-grep rejects is reported once, with ast-grep's message.
ast_grep.config_args({ languageGlobs = { notalang = { '*.x' } } }, '/x')
ast_grep.config_args({ languageGlobs = { notalang = { '*.x' } } }, '/x')
assert(#notifications == 1 and notifications[1].level == vim.log.levels.ERROR, vim.inspect(notifications))
assert(notifications[1].message:find('Language `notalang` is not supported', 1, true), notifications[1].message)
notifications = {}
ast_grep.config_args({
  customLanguages = { gone = { libraryPath = '/nonexistent/gone.so', extensions = { 'gone' } } },
}, '/x')
assert(#notifications == 1 and notifications[1].message:find('custom language', 1, true), vim.inspect(notifications))
notifications = {}
-- Broken YAML text, and a mistyped path (a single line that is no file), are reported too.
ast_grep.config_args('languageGlobs:\n  lua: [unclosed\n', '/x')
assert(#notifications == 1 and notifications[1].message:find('ast-grep rejected', 1, true), vim.inspect(notifications))
notifications = {}
ast_grep.config_args('~/no/such/sgconfig.yml', '/x')
assert(#notifications == 1, vim.inspect(notifications))
notifications = {}

-- Real searches: code.foo holds Lua code; languageGlobs makes ast-grep parse it.
local root = vim.fn.tempname()
vim.fn.mkdir(root, 'p')
vim.fn.writefile({ 'local x = require("mod") -- in foo' }, root .. '/code.foo')
vim.fn.writefile({ 'local y = require("other") -- in lua' }, root .. '/real.lua')
local telescope = require('telescope')
local telescope_state = require('telescope.state')
local function search(setup, opts, prompt)
  telescope.setup({ defaults = { initial_mode = 'normal' }, extensions = { editable = setup } })
  telescope.load_extension('editable')
  telescope.extensions.editable.ast_grep(vim.tbl_extend('force', { cwd = root, lang = 'lua' }, opts or {}))
  local picker = telescope_state.get_status(telescope_state.get_existing_prompt_bufnrs()[1]).picker
  assert(vim.wait(3000, function() return type(picker.manager) == 'table' end, 10))
  picker:set_prompt(prompt or 'require($M)')
  vim.wait(1500, function() return picker.manager:num_results() >= 2 end, 10)
  vim.wait(200)
  local files = {}
  for entry in picker.manager:iter() do files[#files + 1] = vim.fn.fnamemodify(entry.filename, ':t') end
  table.sort(files)
  require('telescope.actions').close(picker.prompt_bufnr)
  return files
end
local globs = { ast_grep = { sgconfig = { languageGlobs = { lua = { '*.foo' } } } } }
assert(vim.deep_equal(search({}), { 'real.lua' }))
assert(vim.deep_equal(search(globs), { 'code.foo', 'real.lua' }), vim.inspect(search(globs)))
-- The same configuration as YAML text.
local yaml_globs = { ast_grep = { sgconfig = 'languageGlobs:\n  lua:\n    - "*.foo"\n' } }
assert(vim.deep_equal(search(yaml_globs), { 'code.foo', 'real.lua' }), vim.inspect(search(yaml_globs)))
assert(vim.deep_equal(search({}, { sgconfig = 'languageGlobs: {lua: ["*.foo"]}' }), { 'code.foo', 'real.lua' }))
-- Per call: false turns it off, a table replaces it.
assert(vim.deep_equal(search(globs, { sgconfig = false }), { 'real.lua' }))
assert(vim.deep_equal(search({}, { sgconfig = globs.ast_grep.sgconfig }), { 'code.foo', 'real.lua' }))
-- A function decides per root.
local for_root = { ast_grep = { sgconfig = function(r) return r == root and globs.ast_grep.sgconfig or nil end } }
assert(vim.deep_equal(search(for_root), { 'code.foo', 'real.lua' }))
-- Rule-based presets (ast-grep scan) use it as well.
local function comments(setup)
  return search(setup, { rule = ast_grep.rules.comments }, 'in ')
end
assert(vim.deep_equal(comments(globs), { 'code.foo', 'real.lua' }), vim.inspect(comments(globs)))
assert(vim.deep_equal(comments({ ast_grep = { sgconfig = false } }), { 'real.lua' }))
-- Without the option, a project's own sgconfig.yml still applies.
vim.fn.writefile({ 'languageGlobs:', '  lua: ["*.foo"]' }, root .. '/sgconfig.yml')
assert(vim.deep_equal(search({ ast_grep = { sgconfig = nil } }), { 'code.foo', 'real.lua' }))
vim.fn.delete(root .. '/sgconfig.yml')
-- A later setup() replaces the sgconfig rather than merging into it.
telescope.setup({ extensions = { editable = globs } })
telescope.setup({ extensions = { editable = { ast_grep = { filetype_langs = {} } } } })
assert(vim.deep_equal(search({}), { 'real.lua' }))

-- filetype_langs: which ast-grep language `lang = true` picks for a filetype.
local bufnr = vim.api.nvim_create_buf(true, false)
vim.bo[bufnr].filetype = 'c'
assert(ast_grep.resolve_lang({ lang = true, bufnr = bufnr }) == 'c')
telescope.setup({ extensions = { editable = { ast_grep = { filetype_langs = { c = 'cpp' } } } } })
telescope.load_extension('editable')
assert(ast_grep.resolve_lang({ lang = true, bufnr = bufnr }) == 'cpp')
vim.bo[bufnr].filetype = 'typescriptreact'
assert(ast_grep.resolve_lang({ lang = true, bufnr = bufnr }) == 'tsx', 'defaults are kept')
-- In the picker title.
vim.bo[bufnr].filetype = 'c'
vim.api.nvim_set_current_buf(bufnr)
telescope.extensions.editable.ast_grep({ cwd = root, lang = true })
local picker = telescope_state.get_status(telescope_state.get_existing_prompt_bufnrs()[1]).picker
assert(picker.prompt_title:find('<cpp>', 1, true), picker.prompt_title)
require('telescope.actions').close(picker.prompt_bufnr)

assert(#notifications == 0, vim.inspect(notifications))
vim.notify = notify
print('sgconfig tests passed')
