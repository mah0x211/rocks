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
--- Renders operation results as a Markdown job summary for GitHub Actions.
local concat = table.concat
local rockspec = require('rockup.rockspec')

--- Describes a rockspec path by the package and version its filename names
--- ("foo 1.0.0-1"), or returns the path unchanged if it names none.
--- @param path string
--- @return string
local function package_of(path)
    local name, version = rockspec.parse_filename(path:match('([^/]+)$'))
    if not name then
        return path
    end
    return name .. ' ' .. version
end

--- Describes a `<repository>/<rockspec filename>` entry of an operation report
--- as "foo 1.0.0-1 (lua-foo)".
--- @param path string
--- @return string
local function describe(path)
    local repo = path:match('^(.+)/[^/]+$')
    local pkg = package_of(path)
    if not repo or pkg == path then
        return path
    end
    return pkg .. ' (' .. repo .. ')'
end

--- Maps fn over a list.
local function map(list, fn)
    local out = {}
    for i, v in ipairs(list or {}) do
        out[i] = fn(v)
    end
    return out
end

--- Appends a list heading followed by one indented item per line, so that a
--- run changing many packages stays readable.
--- @param lines string[]
--- @param indent string
--- @param heading string
--- @param items string[]
local function append_list(lines, indent, heading, items)
    lines[#lines + 1] = indent .. heading
    for _, item in ipairs(items) do
        lines[#lines + 1] = indent .. '    - ' .. item
    end
end

--- Joins the non-zero counts as "1 added, 2 updated".
--- @param kinds table[] {label, list} pairs
--- @return string[]
local function nonzero(kinds)
    local parts = {}
    for _, kind in ipairs(kinds) do
        local n = kind[2] and #kind[2] or 0
        if n > 0 then
            parts[#parts + 1] = n .. ' ' .. kind[1]
        end
    end
    return parts
end

--- Summarizes a source's report as "3 repositories scanned; 1 added, 2
--- updated; 1 failed", leaving out the counts that are zero.
local function counts(report)
    local scanned = report.repos_scanned
    local text = string.format('%d %s scanned', scanned,
                               scanned == 1 and 'repository' or 'repositories')
    local changes = nonzero({
        {
            'added',
            report.added,
        },
        {
            'updated',
            report.updated,
        },
        {
            'removed',
            report.deleted,
        },
    })
    text = text .. '; ' ..
               (#changes > 0 and concat(changes, ', ') or 'no changes')
    local problems = nonzero({
        {
            'rejected',
            report.rejected,
        },
        {
            'invalid',
            report.invalid,
        },
        {
            'failed',
            report.failed,
        },
    })
    if #problems > 0 then
        text = text .. '; ' .. concat(problems, ', ')
    end
    return text
end

--- Formats the result of a full sync run.
--- @param aggregate table from sync.run_all
--- @return string markdown
local function format_sync(aggregate)
    local lines = {
        '## rockup sync',
    }
    for _, entry in ipairs(aggregate.sources) do
        local r = entry.result
        local label = entry.owner
        if r.error then
            lines[#lines + 1] = string.format('- `%s`: failed (%s)', label, r.error)
        elseif r.skipped then
            lines[#lines + 1] = string.format('- `%s`: skipped (%s)', label, r.reason or 'n/a')
        else
            lines[#lines + 1] = string.format('- `%s`: %s', label,
                                              counts(r.report))
            if r.report.failed and #r.report.failed > 0 then
                local failures = {}
                for _, f in ipairs(r.report.failed) do
                    failures[#failures + 1] = f.repo .. ' (' .. f.reason .. ')'
                end
                lines[#lines + 1] = string.format('    - failed repos: %s',
                    concat(failures, '; '))
            end
            for _, kind in ipairs({
                {
                    'added',
                    r.report.added,
                },
                {
                    'updated',
                    r.report.updated,
                },
                {
                    'removed',
                    r.report.deleted,
                },
            }) do
                if kind[2] and #kind[2] > 0 then
                    append_list(lines, '    ',
                                string.format('- %s (%d):', kind[1], #kind[2]),
                                map(kind[2], describe))
                end
            end
            local function detail(name, items)
                if items and #items > 0 then
                    local parts = {}
                    for _, x in ipairs(items) do
                        parts[#parts + 1] = x.path .. ' (' .. x.reason .. ')'
                    end
                    lines[#lines + 1] = string.format('    - %s: %s', name,
                        concat(parts, '; '))
                end
            end
            detail('rejected', r.report.rejected)
            detail('invalid', r.report.invalid)
        end
    end
    if not aggregate.changed then
        lines[#lines + 1] = ''
        lines[#lines + 1] = 'No changes in the crawled sources.'
    end
    return concat(lines, '\n') .. '\n'
end

--- Formats a control operation report (ignore / unignore / scan).
--- @param title string
--- @param report table
--- @return string markdown
local function format_control(title, report)
    local lines = {
        '## ' .. title,
    }
    local function section(name, items)
        if items and #items > 0 then
            lines[#lines + 1] = string.format('- %s (%d): %s', name, #items,
                concat(items, ', '))
        end
    end
    section('ignored', report.ignored)
    section('re-included', report.unignored)
    for _, kind in ipairs({
        {
            'added',
            report.added,
        },
        {
            'updated',
            report.updated,
        },
        {
            'removed',
            report.deleted,
        },
    }) do
        if kind[2] and #kind[2] > 0 then
            append_list(lines, '',
                        string.format('- %s (%d):', kind[1], #kind[2]),
                        map(kind[2], describe))
        end
    end
    if report.rejected and #report.rejected > 0 then
        local reasons = {}
        for _, r in ipairs(report.rejected) do
            reasons[#reasons + 1] = r.path .. ' (' .. r.reason .. ')'
        end
        lines[#lines + 1] = string.format('- rejected (%d): %s', #report.rejected,
            concat(reasons, '; '))
    end
    if report.invalid and #report.invalid > 0 then
        local reasons = {}
        for _, r in ipairs(report.invalid) do
            reasons[#reasons + 1] = r.path .. ' (' .. r.reason .. ')'
        end
        lines[#lines + 1] = string.format('- invalid (%d): %s', #report.invalid,
            concat(reasons, '; '))
    end
    return concat(lines, '\n') .. '\n'
end

--- Formats the current exclusion and source state.
--- @param ignored table[] repos rows
--- @param sources table[] sources rows
--- @return string markdown
local function format_state(ignored, sources)
    local lines = {
        '## registry state',
        string.format('- excluded repositories: %d', #ignored),
    }
    for _, repo in ipairs(ignored) do
        lines[#lines + 1] = string.format('  - `%s/%s`', repo.owner, repo.repo)
    end
    lines[#lines + 1] = string.format('- crawl sources: %d', #sources)
    for _, source in ipairs(sources) do
        lines[#lines + 1] = string.format('  - `%s/%s` (%s)', source.host, source.owner,
            source.enabled == 1 and 'enabled' or 'disabled')
    end
    return concat(lines, '\n') .. '\n'
end

--- Appends the body that lists, one package per line, the rockspecs that
--- changes adds, updates and removes.
--- @param lines string[]
--- @param changes table {added = string[], updated = string[], removed = string[]}
local function append_changes(lines, changes)
    for _, kind in ipairs({
        'added',
        'updated',
        'removed',
    }) do
        local items = changes[kind]
        if #items > 0 then
            lines[#lines + 1] = ''
            lines[#lines + 1] = kind .. ':'
            for _, path in ipairs(items) do
                lines[#lines + 1] = '- ' .. package_of(path)
            end
        end
    end
end

--- Formats the commit message of a registry publish. The subject says what the
--- publish changed, and the body lists the packages whose rockspecs it adds,
--- updates and removes, so the served branch's history records when each
--- version was published. A single change is named in the subject alone.
--- @param changes table {added = string[], updated = string[], removed = string[]}
--- paths of rockspecs relative to the served directory
--- @return string message
local function format_registry_message(changes)
    local added, updated, removed = #changes.added, #changes.updated,
                                    #changes.removed
    local total = added + updated + removed
    if total == 0 then
        return 'Rebuild the registry manifests\n'
    elseif total == 1 then
        local verb, path
        if added == 1 then
            verb, path = 'Publish', changes.added[1]
        elseif updated == 1 then
            verb, path = 'Update', changes.updated[1]
        else
            verb, path = 'Remove', changes.removed[1]
        end
        return verb .. ' ' .. package_of(path) .. '\n'
    end

    local subject
    if added + updated == 0 then
        subject = string.format('Remove %d rockspecs', removed)
    else
        local parts = nonzero({
            {
                'new',
                changes.added,
            },
            {
                'updated',
                changes.updated,
            },
            {
                'removed',
                changes.removed,
            },
        })
        local last = table.remove(parts)
        local list = #parts > 0 and concat(parts, ', ') .. ' and ' .. last or
                         last
        subject = 'Publish ' .. list .. ' rockspecs'
    end
    local lines = {
        subject,
    }
    append_changes(lines, changes)
    return concat(lines, '\n') .. '\n'
end

--- Formats the commit message that records a run's state in rocks.db. The
--- subject names the command that ran; the body lists the rockspecs the run
--- published, even a single one, since the subject does not name it.
--- @param command string
--- @param changes table {added = string[], updated = string[], removed = string[]}
--- @return string message
local function format_db_message(command, changes)
    local lines = {
        string.format('Record %s results in rocks.db', command),
    }
    append_changes(lines, changes)
    return concat(lines, '\n') .. '\n'
end

return {
    format_sync = format_sync,
    format_control = format_control,
    format_state = format_state,
    format_registry_message = format_registry_message,
    format_db_message = format_db_message,
}
