--
-- MIT License
--
-- Copyright (c) 2026 Masatoshi Fukunaga
--
-- Permission is hereby granted, free of charge, to any person obtaining a copy
-- of this software and associated documentation files (the "Software"), to deal
-- in the Software without restriction, including without limitation the rights
-- to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
-- copies of the Software, and to permit persons to whom the Software is
-- furnished to do so, subject to the following conditions:
--
-- The above copyright notice and this permission notice shall be included in all
-- copies or substantial portions of the Software.
--
-- THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
-- IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
-- FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
-- AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
-- LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
-- OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
-- SOFTWARE.
--
--- Materializes the registry that LuaRocks serves. rocks.db is the source of
--- truth; the served directory is rebuilt to contain exactly the active
--- rockspecs as flat `<name>-<version>-<revision>.rockspec` files (the layout the
--- LuaRocks client expects), after which the LuaRocks manifests are regenerated.
---
--- Development versions (scm and dev) are served from the `dev/` subdirectory
--- with a manifest of their own, as luarocks.org does: `luarocks --dev` looks for
--- them there, and without --dev a client never selects one over a release.
local sh = require('rockup.sh')
local rockspec = require('rockup.rockspec')

--- the subdirectory that serves development versions
local DEV_DIR = 'dev'

--- Reports whether a rockspec filename names a development version.
--- @param filename string
--- @return boolean
local function is_dev_rockspec(filename)
    local _, version = rockspec.parse_filename(filename)
    local base = version and version:match('^(.-)%-%d+$')
    return base == 'scm' or base == 'dev'
end

--- Lists the basenames of rockspec files in a directory.
--- @param dir string
--- @return string[]
local function existing_rockspecs(dir)
    local code, out = sh.exec({
        'find',
        dir,
        '-maxdepth',
        '1',
        '-name',
        '*.rockspec',
        '-printf',
        '%f\n',
    })
    if code ~= 0 then
        return {}
    end
    local names = {}
    for name in (out .. '\n'):gmatch('(.-)\n') do
        if name ~= '' then
            names[#names + 1] = name
        end
    end
    return names
end

--- Creates the `dev/` subdirectory of the served directory. It exists even when
--- no development version is served, so its manifest can always be published
--- and a client using --dev finds an empty one instead of none.
--- @param dir string
local function ensure_dev_dir(dir)
    local code, out = sh.exec({
        'mkdir',
        '-p',
        dir .. '/' .. DEV_DIR,
    })
    if code ~= 0 then
        error('cannot create ' .. DEV_DIR .. ' directory: ' .. out)
    end
end

--- Rebuilds the served directory from the active rockspecs in rocks.db. Active
--- rockspecs are written as flat files, development versions under `dev/`, and
--- any rockspec file that is no longer active, or that is no longer in the
--- directory its version belongs to, is removed, so deletions and name changes
--- leave no orphans.
--- @param conn DB
--- @param dir string served directory (e.g. the gh-pages working tree)
--- @return table {written = string[], removed = string[]} paths relative to dir
local function materialize(conn, dir)
    ensure_dev_dir(dir)

    local want = {}
    local written = {}
    for _, row in ipairs(conn:list_active_rockspecs()) do
        if row.content ~= nil then
            local rel = row.filename
            if is_dev_rockspec(row.filename) then
                rel = DEV_DIR .. '/' .. row.filename
            end
            want[rel] = true
            local fh = assert(io.open(dir .. '/' .. rel, 'wb'))
            fh:write(row.content)
            fh:close()
            written[#written + 1] = rel
        end
    end

    local removed = {}
    for _, prefix in ipairs({
        '',
        DEV_DIR .. '/',
    }) do
        for _, name in ipairs(existing_rockspecs(dir .. '/' .. prefix)) do
            local rel = prefix .. name
            if not want[rel] then
                os.remove(dir .. '/' .. rel)
                removed[#removed + 1] = rel
            end
        end
    end

    return {
        written = written,
        removed = removed,
    }
end

--- Regenerates the LuaRocks manifest of one directory and refreshes the
--- per-version manifest zip archives the LuaRocks client downloads.
--- `make_manifest` reads only the rockspecs directly in dir, so the release and
--- dev manifests stay separate.
--- @param dir string
local function make_manifest(dir)
    local code, out = sh.exec({
        'luarocks-admin',
        'make_manifest',
        dir,
    })
    if code ~= 0 then
        error('make_manifest failed: ' .. out)
    end

    -- Produce deterministic zips: identical manifest content yields byte-identical
    -- archives (fixed mtime via touch, no extra attributes via -X), so a no-op
    -- republish does not create a spurious commit.
    local zip_cmd = 'cd ' .. sh.shquote(dir) .. [[ && for m in manifest-5.*; do
        case "$m" in *.zip) continue ;; esac
        [ -f "$m" ] || continue
        touch -d @0 "$m"
        rm -f "$m.zip"
        zip -qX "$m.zip" "$m"
    done]]
    local zcode, zout = sh.exec({
        'sh',
        '-c',
        zip_cmd,
    })
    if zcode ~= 0 then
        error('manifest zip failed: ' .. zout)
    end
end

--- Regenerates the LuaRocks manifests for the served directory and for its
--- `dev/` subdirectory.
--- @param dir string
local function regenerate_manifest(dir)
    ensure_dev_dir(dir)
    make_manifest(dir)
    make_manifest(dir .. '/' .. DEV_DIR)
end

--- Lists the rockspecs that the staged changes of the served directory's git
--- working tree add, update and remove. A rockspec that moves between the top
--- level and `dev/` is listed as removed from one and added to the other.
--- @param dir string
--- @return table {added = string[], updated = string[], removed = string[]}
--- paths relative to dir
local function staged_rockspec_changes(dir)
    local code, out = sh.exec({
        'git',
        '-C',
        dir,
        'diff',
        '--cached',
        '--no-renames',
        '--name-status',
        '-z',
        '--',
        '*.rockspec',
    })
    if code ~= 0 then
        error('git diff failed: ' .. out)
    end

    -- with -z, git writes each status and path as its own NUL-terminated
    -- field and leaves paths unquoted, whatever bytes they contain
    local fields = {}
    for field in out:gmatch('([^%z]*)%z') do
        fields[#fields + 1] = field
    end

    -- a type change (T), such as a file replaced by a symbolic link, still
    -- serves different content under the same name
    local kinds = {
        A = 'added',
        M = 'updated',
        T = 'updated',
        D = 'removed',
    }
    local changes = {
        added = {},
        updated = {},
        removed = {},
    }
    for i = 1, #fields, 2 do
        local status, path = fields[i], fields[i + 1]
        local list = changes[kinds[status]]
        if not list or not path then
            error(string.format('unexpected git diff status %q for %q', status,
                                tostring(path)))
        end
        list[#list + 1] = path
    end
    return changes
end

return {
    materialize = materialize,
    regenerate_manifest = regenerate_manifest,
    staged_rockspec_changes = staged_rockspec_changes,
}
