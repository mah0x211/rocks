rockspec_format = "3.0"
package = "io-uring"
version = "dev-1"
source = {
    url = "git+https://github.com/mah0x211/lua-io-uring.git",
}
description = {
    summary = "io-uring bindings for lua",
    homepage = "https://github.com/mah0x211/lua-io-uring",
    license = "MIT/X11",
    maintainer = "Masatoshi Fukunaga",
}
dependencies = {
    "lua >= 5.1",
    "errno >= 0.7.0",
    "error >= 0.15.0",
}
build_dependencies = {
    "luarocks-build-hooks >= 0.8.0",
    "configh >= 0.6.0",
}
build = {
    type = "hooks",
    before_build = {
        "configure.lua",
        "$(extra-vars)",
    },
    -- extra values to append to CFLAGS
    extra_variables = {
        CFLAGS = "-Wall -Wno-trigraphs -Wmissing-field-initializers -Wreturn-type -Wmissing-braces -Wparentheses -Wno-switch -Wunused-function -Wunused-label -Wunused-parameter -Wunused-variable -Wunused-value -Wuninitialized -Wunknown-pragmas -Wshadow -Wsign-compare",
    },
    -- appends --coverage to CFLAGS and LIBFLAG when IO_URING_COVERAGE=1
    conditional_variables = {
        IO_URING_COVERAGE = {
            CFLAGS = "--coverage",
            LIBFLAG = "--coverage",
        },
    },
    modules = {
        ["io.uring"] = {
            -- glob pattern expanded by configure.lua hook at build time
            sources = {
                "impl/*.c",
            },
            incdirs = {
                "src",
                "$(DEP_ERRNO_INCDIR)",
                "$(DEP_ERROR_INCDIR)",
            },
        },
    },
}
