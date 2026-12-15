require('luacov')
local testcase = require('testcase')
local assert = require('assert')
local report = require('rockup.report')

local function sync_result(report_tbl, extra)
    local r = {
        skipped = false,
        changed = true,
        report = report_tbl,
    }
    for k, v in pairs(extra or {}) do
        r[k] = v
    end
    return r
end

local function empty_report(overrides)
    local rep = {
        repos_scanned = 0,
        added = {},
        updated = {},
        deleted = {},
        rejected = {},
        invalid = {},
        failed = {},
    }
    for k, v in pairs(overrides or {}) do
        rep[k] = v
    end
    return rep
end

function testcase.format_sync_reports_changes_and_skips()
    local md = report.format_sync({
        changed = true,
        sources = {
            {
                owner = 'mah0x211',
                result = sync_result(empty_report({
                    repos_scanned = 3,
                    added = {
                        'a',
                        'b',
                    },
                    deleted = {
                        'c',
                    },
                })),
            },
            {
                owner = 'other',
                result = {
                    skipped = true,
                    reason = 'not due',
                },
            },
        },
    })
    assert.match(md, 'rockup sync')
    assert.match(md, '- `mah0x211`: 3 repositories scanned; 2 added, 1 removed\n', true)
    assert.match(md, '`other`: skipped %(not due%)', false)
end

function testcase.format_sync_notes_no_changes()
    local md = report.format_sync({
        changed = false,
        sources = {},
    })
    assert.match(md, 'No changes')
end

function testcase.format_sync_reports_source_failures()
    local md = report.format_sync({
        changed = false,
        sources = {
            {
                owner = 'mah0x211',
                result = {
                    error = 'boom',
                },
            },
        },
    })
    assert.match(md, 'failed %(boom%)', false)
end

function testcase.format_sync_lists_changed_packages()
    -- each source lists the packages it added, updated and removed by name,
    -- version and repository, one package per line
    local md = report.format_sync({
        changed = true,
        sources = {
            {
                owner = 'mah0x211',
                result = sync_result(empty_report({
                    repos_scanned = 3,
                    added = {
                        'lua-time-clock/time-clock-0.6.0-1.rockspec',
                    },
                    updated = {
                        'lua-foo/foo-scm-1.rockspec',
                        'lua-baz/baz-scm-1.rockspec',
                    },
                    deleted = {
                        'lua-bar/bar-1.0.0-1.rockspec',
                    },
                })),
            },
        },
    })
    assert.match(md, table.concat({
        '    - added (1):',
        '        - time-clock 0.6.0-1 (lua-time-clock)',
        '    - updated (2):',
        '        - foo scm-1 (lua-foo)',
        '        - baz scm-1 (lua-baz)',
        '    - removed (1):',
        '        - bar 1.0.0-1 (lua-bar)',
        '',
    }, '\n'), true)
end

function testcase.format_sync_summarizes_counts_in_words()
    local md = report.format_sync({
        changed = true,
        sources = {
            {
                owner = 'a',
                result = sync_result(empty_report({
                    repos_scanned = 1,
                })),
            },
            {
                owner = 'b',
                result = sync_result(empty_report({
                    repos_scanned = 2,
                    updated = {
                        'lua-x/x-scm-1.rockspec',
                    },
                    rejected = {
                        {
                            path = 'lua-y/y-1.0.0-1.rockspec',
                            reason = 'r',
                        },
                    },
                    invalid = {
                        {
                            path = 'lua-z/z-1.0.0-1.rockspec',
                            reason = 'r',
                        },
                    },
                    failed = {
                        {
                            repo = 'lua-w',
                            reason = 'r',
                        },
                    },
                })),
            },
        },
    })
    -- counts that are zero are left out
    assert.match(md, '- `a`: 1 repository scanned; no changes\n', true)
    assert.match(md,
                 '- `b`: 2 repositories scanned; 1 updated; 1 rejected, 1 invalid, 1 failed\n',
                 true)
end

function testcase.format_sync_omits_empty_package_lists()
    local md = report.format_sync({
        changed = false,
        sources = {
            {
                owner = 'mah0x211',
                result = sync_result(empty_report({
                    repos_scanned = 1,
                })),
            },
        },
    })
    assert.not_match(md, 'added (', true)
    assert.not_match(md, 'updated (', true)
    assert.not_match(md, 'removed (', true)
end

function testcase.format_sync_lists_rejected_and_invalid_details()
    local md = report.format_sync({
        changed = true,
        sources = {
            {
                owner = 'mah0x211',
                result = sync_result(empty_report({
                    repos_scanned = 2,
                    rejected = {
                        {
                            path = 'lua-foo/foo-1.0.0-1.rockspec',
                            reason = 'name/version foo 1.0.0-1 already published by mah0x211/lua-bar',
                        },
                    },
                    invalid = {
                        {
                            path = 'lua-baz/baz-2.0.0-1.rockspec',
                            reason = 'luarocks lint failed',
                        },
                    },
                })),
            },
        },
    })
    assert.match(md, 'rejected: lua%-foo/foo%-1.0.0%-1.rockspec %(name/version', false)
    assert.match(md, 'invalid: lua%-baz/baz%-2.0.0%-1.rockspec %(luarocks lint failed%)', false)
end

function testcase.format_sync_lists_failed_repositories()
    local md = report.format_sync({
        changed = true,
        sources = {
            {
                owner = 'mah0x211',
                result = sync_result(empty_report({
                    repos_scanned = 2,
                    added = {
                        'lua-good/good-1.0.0-1.rockspec',
                    },
                    failed = {
                        {
                            repo = 'lua-bad',
                            reason = 'git fetch failed',
                        },
                    },
                })),
            },
        },
    })
    assert.match(md, '1 failed', true)
    assert.match(md, 'failed repos: lua%-bad %(git fetch failed%)', false)
end

function testcase.format_control_lists_sections()
    local md = report.format_control('exclude', {
        ignored = {
            'mah0x211/lua-foo',
        },
        unignored = {},
        added = {},
        updated = {},
        deleted = {
            'lua-foo/foo-1.0.0-1.rockspec',
        },
        rejected = {},
        invalid = {},
    })
    assert.match(md, '## exclude')
    assert.match(md, 'ignored %(1%): mah0x211/lua%-foo', false)
    assert.match(md, '- removed (1):\n    - foo 1.0.0-1 (lua-foo)\n', true)
end

local function changes(added, updated, removed)
    return {
        added = added or {},
        updated = updated or {},
        removed = removed or {},
    }
end

function testcase.format_registry_message_names_a_single_change_in_the_subject()
    -- a single change needs no body: the subject names the package
    assert.equal(report.format_registry_message(changes({
        'time-clock-0.6.0-1.rockspec',
    })), 'Publish time-clock 0.6.0-1\n')
    assert.equal(report.format_registry_message(changes(nil, {
        'dev/net-scm-1.rockspec',
    })), 'Update net scm-1\n')
    assert.equal(report.format_registry_message(changes(nil, nil, {
        'old-0.1.0-1.rockspec',
    })), 'Remove old 0.1.0-1\n')
end

function testcase.format_registry_message_counts_several_changes()
    local msg = report.format_registry_message(changes({
        'time-clock-0.6.0-1.rockspec',
    }, {
        'dev/net-scm-1.rockspec',
        'dev/act-scm-1.rockspec',
    }, {
        'old-0.1.0-1.rockspec',
    }))
    assert.equal(msg, table.concat({
        'Publish 1 new, 2 updated and 1 removed rockspecs',
        '',
        'added:',
        '- time-clock 0.6.0-1',
        '',
        'updated:',
        '- net scm-1',
        '- act scm-1',
        '',
        'removed:',
        '- old 0.1.0-1',
        '',
    }, '\n'))

    -- kinds without changes are left out of the subject and the body
    msg = report.format_registry_message(changes({
        'a-1.0.0-1.rockspec',
        'b-1.0.0-1.rockspec',
    }))
    assert.equal(msg, 'Publish 2 new rockspecs\n\nadded:\n- a 1.0.0-1\n- b 1.0.0-1\n')
    msg = report.format_registry_message(changes({
        'a-1.0.0-1.rockspec',
    }, {
        'b-1.0.0-1.rockspec',
    }))
    assert.match(msg, '^Publish 1 new and 1 updated rockspecs\n', false)
end

function testcase.format_registry_message_for_removals_only()
    local msg = report.format_registry_message(changes(nil, nil, {
        'a-1.0.0-1.rockspec',
        'b-1.0.0-1.rockspec',
    }))
    assert.equal(msg, 'Remove 2 rockspecs\n\nremoved:\n- a 1.0.0-1\n- b 1.0.0-1\n')
end

function testcase.format_registry_message_without_rockspec_changes()
    assert.equal(report.format_registry_message(changes()),
                 'Rebuild the registry manifests\n')
end

function testcase.format_db_message_names_the_command_and_lists_changes()
    -- unlike the registry message, a single change is listed in the body,
    -- because the subject names the command rather than the package
    assert.equal(report.format_db_message('sync', changes({
        'time-clock-0.6.0-1.rockspec',
    })), 'Record sync results in rocks.db\n\nadded:\n- time-clock 0.6.0-1\n')
    assert.equal(report.format_db_message('exclude', changes()),
                 'Record exclude results in rocks.db\n')
end

function testcase.format_state_lists_excluded_and_sources()
    local md = report.format_state({
        {
            owner = 'mah0x211',
            repo = 'lua-foo',
        },
    }, {
        {
            host = 'github.com',
            owner = 'mah0x211',
            enabled = 1,
        },
    })
    assert.match(md, 'excluded repositories: 1')
    assert.match(md, '`mah0x211/lua%-foo`', false)
    assert.match(md, 'crawl sources: 1')
    assert.match(md, 'enabled')
end
