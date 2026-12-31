std = 'lua51'
max_line_length = false
read_globals = { 'import', 'export', 'LOC', '_PLUGIN' }

files['tests/lua/offscreen.lua'] = {
  read_globals = { '__capture', '__edit', '__HOST_CONFIG' },
}
