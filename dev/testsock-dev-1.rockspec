package = "testsock"
version = "dev-1"
source = {
    url = "git+https://github.com/mah0x211/lua-io-uring.git",
}
description = {
    summary = "socket functions used only by the tests of io-uring",
    license = "MIT/X11",
}
dependencies = {
    "lua >= 5.1",
}
build = {
    type = "builtin",
    modules = {
        testsock = "testsock.c",
    },
}
