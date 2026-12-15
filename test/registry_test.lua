require('luacov')
local testcase = require('testcase')
local assert = require('assert')
local db = require('rockup.db')
local sh = require('rockup.sh')
local registry = require('rockup.registry')

local function tmpdir()
    local d = os.tmpname()
    os.remove(d)
    sh.exec({
        'mkdir',
        '-p',
        d,
    })
    return d
end

local function read_file(path)
    local fh = io.open(path, 'rb')
    if not fh then
        return nil
    end
    local data = fh:read('*a')
    fh:close()
    return data
end

local function seed(conn, repo, filename, name, version, content)
    conn:upsert_rockspec({
        host = 'github.com',
        owner = 'mah0x211',
        repo = repo,
        filename = filename,
        name = name,
        version = version,
        content = content,
    })
end

function testcase.materialize_writes_active_and_removes_orphans()
    local conn = db.open(':memory:')
    seed(conn, 'lua-foo', 'foo-1.0.0-1.rockspec', 'foo', '1.0.0-1', 'FOO-CONTENT')
    seed(conn, 'lua-bar', 'bar-2.0.0-1.rockspec', 'bar', '2.0.0-1', 'BAR-CONTENT')
    -- a soft-deleted rockspec must not be served
    seed(conn, 'lua-baz', 'baz-1.0.0-1.rockspec', 'baz', '1.0.0-1', 'BAZ-CONTENT')
    conn:soft_delete_rockspec({
        host = 'github.com',
        owner = 'mah0x211',
        repo = 'lua-baz',
        filename = 'baz-1.0.0-1.rockspec',
    })

    local dir = tmpdir()
    -- a stale file left from a previous publish
    local orphan = dir .. '/old-9.9.9-1.rockspec'
    local fh = assert(io.open(orphan, 'w'))
    fh:write('stale')
    fh:close()

    local result = registry.materialize(conn, dir)
    assert.equal(#result.written, 2)
    assert.equal(#result.removed, 1)
    assert.equal(result.removed[1], 'old-9.9.9-1.rockspec')

    assert.equal(read_file(dir .. '/foo-1.0.0-1.rockspec'), 'FOO-CONTENT')
    assert.equal(read_file(dir .. '/bar-2.0.0-1.rockspec'), 'BAR-CONTENT')
    assert.is_nil(read_file(dir .. '/baz-1.0.0-1.rockspec'))
    assert.is_nil(read_file(orphan))

    sh.exec({
        'rm',
        '-rf',
        dir,
    })
    conn:close()
end

function testcase.materialize_serves_dev_versions_under_dev()
    -- LuaRocks clients look for scm/dev versions only in the dev/ manifest
    -- (luarocks --dev), so they must not be served next to the releases
    local conn = db.open(':memory:')
    seed(conn, 'lua-foo', 'foo-1.0.0-1.rockspec', 'foo', '1.0.0-1',
         'FOO-RELEASE')
    seed(conn, 'lua-foo', 'foo-scm-1.rockspec', 'foo', 'scm-1', 'FOO-SCM')
    seed(conn, 'lua-bar', 'bar-dev-1.rockspec', 'bar', 'dev-1', 'BAR-DEV')

    local dir = tmpdir()
    sh.exec({
        'mkdir',
        '-p',
        dir .. '/dev',
    })
    -- a dev version published at the top level by the previous layout, and a
    -- stale dev version
    for _, path in ipairs({
        dir .. '/foo-scm-1.rockspec',
        dir .. '/dev/old-scm-1.rockspec',
    }) do
        local fh = assert(io.open(path, 'w'))
        fh:write('stale')
        fh:close()
    end

    local result = registry.materialize(conn, dir)
    table.sort(result.written)
    assert.equal(result.written, {
        'dev/bar-dev-1.rockspec',
        'dev/foo-scm-1.rockspec',
        'foo-1.0.0-1.rockspec',
    })
    table.sort(result.removed)
    assert.equal(result.removed, {
        'dev/old-scm-1.rockspec',
        'foo-scm-1.rockspec',
    })

    assert.equal(read_file(dir .. '/foo-1.0.0-1.rockspec'), 'FOO-RELEASE')
    assert.equal(read_file(dir .. '/dev/foo-scm-1.rockspec'), 'FOO-SCM')
    assert.equal(read_file(dir .. '/dev/bar-dev-1.rockspec'), 'BAR-DEV')
    assert.is_nil(read_file(dir .. '/foo-scm-1.rockspec'))
    assert.is_nil(read_file(dir .. '/bar-dev-1.rockspec'))
    assert.is_nil(read_file(dir .. '/dev/old-scm-1.rockspec'))

    sh.exec({
        'rm',
        '-rf',
        dir,
    })
    conn:close()
end

function testcase.materialize_creates_dev_dir_without_dev_versions()
    -- the dev/ manifest must exist even when no dev version is served, so a
    -- client using --dev does not fail to fetch it
    local conn = db.open(':memory:')
    seed(conn, 'lua-foo', 'foo-1.0.0-1.rockspec', 'foo', '1.0.0-1',
         'FOO-RELEASE')

    local dir = tmpdir()
    registry.materialize(conn, dir)
    local code = sh.exec({
        'test',
        '-d',
        dir .. '/dev',
    })
    assert.equal(code, 0)

    sh.exec({
        'rm',
        '-rf',
        dir,
    })
    conn:close()
end

function testcase.materialize_fails_when_dev_dir_cannot_be_created()
    -- a served directory that is a regular file cannot hold dev/
    local conn = db.open(':memory:')
    local path = os.tmpname()
    local err = assert.throws(registry.materialize, conn, path)
    assert.match(err, 'cannot create dev directory', true)

    os.remove(path)
    conn:close()
end

function testcase.materialize_skips_rows_without_content()
    local conn = db.open(':memory:')
    seed(conn, 'lua-foo', 'foo-1.0.0-1.rockspec', 'foo', '1.0.0-1', nil)

    local dir = tmpdir()
    local result = registry.materialize(conn, dir)
    assert.equal(#result.written, 0)
    assert.is_nil(read_file(dir .. '/foo-1.0.0-1.rockspec'))

    sh.exec({
        'rm',
        '-rf',
        dir,
    })
    conn:close()
end

function testcase.regenerate_manifest_produces_manifests_and_zips()
    local dir = tmpdir()
    local spec = table.concat({
        'package = "foo"',
        'version = "1.0.0-1"',
        'source = { url = "git+https://github.com/mah0x211/lua-foo.git", tag = "v1.0.0" }',
        'description = { summary = "x", license = "MIT" }',
        'build = { type = "builtin", modules = { foo = "foo.lua" } }',
    }, '\n')
    local fh = assert(io.open(dir .. '/foo-1.0.0-1.rockspec', 'w'))
    fh:write(spec)
    fh:close()

    registry.regenerate_manifest(dir)

    assert.not_nil(read_file(dir .. '/manifest'))
    assert.not_nil(read_file(dir .. '/manifest-5.1'))
    assert.not_nil(read_file(dir .. '/manifest-5.1.zip'))
    assert.match(read_file(dir .. '/manifest'), 'foo')

    sh.exec({
        'rm',
        '-rf',
        dir,
    })
end

function testcase.regenerate_manifest_zips_are_deterministic()
    local dir = tmpdir()
    local spec = table.concat({
        'package = "foo"',
        'version = "1.0.0-1"',
        'source = { url = "git+https://github.com/mah0x211/lua-foo.git", tag = "v1.0.0" }',
        'description = { summary = "x", license = "MIT" }',
        'build = { type = "builtin", modules = { foo = "foo.lua" } }',
    }, '\n')
    local fh = assert(io.open(dir .. '/foo-1.0.0-1.rockspec', 'w'))
    fh:write(spec)
    fh:close()

    registry.regenerate_manifest(dir)
    local first = read_file(dir .. '/manifest-5.1.zip')
    registry.regenerate_manifest(dir)
    local second = read_file(dir .. '/manifest-5.1.zip')
    assert.equal(first, second)

    sh.exec({
        'rm',
        '-rf',
        dir,
    })
end

function testcase.regenerate_manifest_builds_a_separate_dev_manifest()
    local dir = tmpdir()
    sh.exec({
        'mkdir',
        '-p',
        dir .. '/dev',
    })
    local function write_spec(path, version, tag)
        local fh = assert(io.open(path, 'w'))
        fh:write(table.concat({
            'package = "foo"',
            'version = "' .. version .. '"',
            'source = { url = "git+https://github.com/mah0x211/lua-foo.git"' ..
                (tag and (', tag = "' .. tag .. '"') or '') .. ' }',
            'description = { summary = "x", license = "MIT" }',
            'build = { type = "builtin", modules = { foo = "foo.lua" } }',
        }, '\n'))
        fh:close()
    end
    write_spec(dir .. '/foo-1.0.0-1.rockspec', '1.0.0-1', 'v1.0.0')
    write_spec(dir .. '/dev/foo-scm-1.rockspec', 'scm-1')

    registry.regenerate_manifest(dir)

    local manifest = read_file(dir .. '/manifest')
    assert.match(manifest, '"1.0.0-1"', true)
    assert.not_match(manifest, '"scm-1"', true)
    local dev_manifest = read_file(dir .. '/dev/manifest')
    assert.match(dev_manifest, '"scm-1"', true)
    assert.not_match(dev_manifest, '"1.0.0-1"', true)
    assert.not_nil(read_file(dir .. '/dev/manifest-5.1.zip'))

    sh.exec({
        'rm',
        '-rf',
        dir,
    })
end

function testcase.regenerate_manifest_builds_an_empty_dev_manifest()
    -- the dev/ directory is created when it does not exist yet
    local dir = tmpdir()

    registry.regenerate_manifest(dir)

    assert.not_nil(read_file(dir .. '/dev/manifest'))
    assert.not_nil(read_file(dir .. '/dev/manifest-5.1.zip'))

    sh.exec({
        'rm',
        '-rf',
        dir,
    })
end

function testcase.staged_rockspec_changes_lists_added_updated_and_removed()
    local dir = tmpdir()
    local function git(...)
        local argv = {
            'git',
            '-C',
            dir,
            '-c',
            'user.name=t',
            '-c',
            'user.email=t@example.com',
            ...,
        }
        local code, out = sh.exec(argv)
        assert.equal(code, 0, out)
    end
    local function write(rel, content)
        local fh = assert(io.open(dir .. '/' .. rel, 'w'))
        fh:write(content)
        fh:close()
    end
    git('init', '-q')
    sh.exec({
        'mkdir',
        '-p',
        dir .. '/dev',
    })
    write('foo-1.0.0-1.rockspec', 'v1')
    write('dev/bar-scm-1.rockspec', 'v1')
    write('manifest', 'v1')
    git('add', '-A')
    git('commit', '-q', '-m', 'base')

    write('foo-1.0.0-1.rockspec', 'v2')
    os.remove(dir .. '/dev/bar-scm-1.rockspec')
    write('baz-2.0.0-1.rockspec', 'v1')
    write('dev/qux-dev-1.rockspec', 'v1')
    -- a change to a file that is not a rockspec is not listed
    write('manifest', 'v2')
    git('add', '-A')

    local changes = registry.staged_rockspec_changes(dir)
    table.sort(changes.added)
    assert.equal(changes, {
        added = {
            'baz-2.0.0-1.rockspec',
            'dev/qux-dev-1.rockspec',
        },
        updated = {
            'foo-1.0.0-1.rockspec',
        },
        removed = {
            'dev/bar-scm-1.rockspec',
        },
    })

    sh.exec({
        'rm',
        '-rf',
        dir,
    })
end

function testcase.staged_rockspec_changes_fails_outside_a_git_tree()
    local dir = tmpdir()
    local err = assert.throws(registry.staged_rockspec_changes, dir)
    assert.match(err, 'git diff failed', true)
    sh.exec({
        'rm',
        '-rf',
        dir,
    })
end

--- Creates an empty git repository in a new temporary directory and returns
--- the directory with a function that runs git there.
local function git_repo()
    local dir = tmpdir()
    local function git(...)
        local code, out = sh.exec({
            'git',
            '-C',
            dir,
            '-c',
            'user.name=t',
            '-c',
            'user.email=t@example.com',
            ...,
        })
        assert.equal(code, 0, out)
        return out
    end
    git('init', '-q')
    return dir, git
end

local function write_file(path, content)
    local fh = assert(io.open(path, 'w'))
    fh:write(content)
    fh:close()
end

function testcase.staged_rockspec_changes_returns_unquoted_paths()
    -- git quotes a path with non-ASCII bytes in its line-oriented output; the
    -- path must come back as the file name itself
    local dir, git = git_repo()
    write_file(dir .. '/caf\195\169-1.0.0-1.rockspec', 'x')
    git('add', '-A')

    local changes = registry.staged_rockspec_changes(dir)
    assert.equal(changes.added, {
        'caf\195\169-1.0.0-1.rockspec',
    })

    sh.exec({
        'rm',
        '-rf',
        dir,
    })
end

function testcase.staged_rockspec_changes_treats_a_type_change_as_updated()
    local dir, git = git_repo()
    write_file(dir .. '/foo-1.0.0-1.rockspec', 'x')
    git('add', '-A')
    git('commit', '-q', '-m', 'base')
    -- replace the regular file with a symbolic link
    os.remove(dir .. '/foo-1.0.0-1.rockspec')
    sh.exec({
        'ln',
        '-s',
        'elsewhere',
        dir .. '/foo-1.0.0-1.rockspec',
    })
    git('add', '-A')

    local changes = registry.staged_rockspec_changes(dir)
    assert.equal(changes, {
        added = {},
        updated = {
            'foo-1.0.0-1.rockspec',
        },
        removed = {},
    })

    sh.exec({
        'rm',
        '-rf',
        dir,
    })
end

function testcase.staged_rockspec_changes_fails_on_an_unmerged_rockspec()
    -- an unmerged entry is neither added, updated nor removed, so it must not
    -- be left out of the list without notice
    local dir, git = git_repo()
    local blob = git('hash-object', '-w', '--stdin', '/dev/null'):match('%x+')
    local entries = {}
    for stage = 1, 3 do
        entries[stage] = string.format('100644 %s %d\tfoo-1.0.0-1.rockspec',
                                       blob, stage)
    end
    local code, out = sh.exec({
        'sh',
        '-c',
        'printf "%s\\n" "$@" | git -C "$0" update-index --index-info',
        dir,
        entries[1],
        entries[2],
        entries[3],
    })
    assert.equal(code, 0, out)

    local err = assert.throws(registry.staged_rockspec_changes, dir)
    assert.match(err, 'unexpected git diff status', true)

    sh.exec({
        'rm',
        '-rf',
        dir,
    })
end
