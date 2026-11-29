# PHP ZTS: OPcache's file cache races on `zend_handlers_table`

A minimal reproducer for a data race in thread-safe (ZTS) PHP with `opcache.file_cache`. The race is in
`init_opcode_serialiser()` (`Zend/zend_vm_execute.skl`). It has crashed PHP 8.5.13 and 8.4.28 and is unchanged on
php-src master.

**The bug.** The first time an opcode handler is serialised for the file cache, PHP builds `zend_handlers_table`. It
does this without a lock, and it publishes the pointer before the table is filled:

```c
zend_handlers_table = malloc(sizeof(HashTable));   /* other threads see the table from here on */
zend_hash_init(zend_handlers_table, ...);          /* ...while it is still being filled */
```

`zend_file_cache_script_store()` runs after `zend_shared_alloc_unlock()`. So when two request threads store their
first scripts at the same time, the second can find the table published but still empty.
`zend_hash_index_find()` then returns NULL, and `zend_serialize_opcode_handler()` reads through it.

## Run it

```sh
docker build -t php-zts-opcache-race .
docker run --rm php-zts-opcache-race                    # 200 runs, 8 threads: PHP as released crashes
docker run --rm php-zts-opcache-race 200 8 --workaround # the table built first, on the main thread: no crash

docker build --build-arg FIX=1 -t php-zts-opcache-race:fix .
docker run --rm php-zts-opcache-race:fix                # PHP with fix.patch: no crash
```

The image builds PHP from php.net's tarball (SHA-256 checked), as `--enable-zts --enable-embed --disable-all`, with
debug symbols. `repro.c` starts PHP through the embed SAPI, and N threads each start a request. A barrier releases
them together to run one small new script each. `run.sh` repeats that in fresh processes with an empty file cache.
It counts the crashes, then catches one under gdb for its stack.

For PHP 8.4:

```sh
docker build --build-arg PHP_VERSION=8.4.28 \
  --build-arg PHP_SHA256=0c8ec360e5dd8154f270b2fd50cd44ecc824e6ee39c85f911312b80d4daecd72 -t php-zts-opcache-race:8.4 .
```

Before 8.5, OPcache runs only under the SAPIs on its list (`accel_find_sapi()`), and embed is not on it. So for PHP
before 8.5, `repro.c` uses the name of a listed threaded SAPI. Only that check reads the name.

## Results

On Linux x86_64 (Docker), 200 runs each:

| PHP                                  | 8 threads   | 2 threads   |
|--------------------------------------|-------------|-------------|
| 8.5.13 as released                   | 173 crashed | 137 crashed |
| 8.5.13, `--workaround`               | 0           |             |
| 8.5.13 with `fix.patch`              | 0           | 0           |
| 8.4.28 as released                   | 180 crashed |             |
| 8.4.28, `--workaround`               | 0           |             |
| 8.4.28 with `fix.patch`              | 0           |             |

The file cache was at work in every series. `run.sh` prints how many scripts the last run stored (all of them, each
time), and it fails if OPcache stored nothing (by default it does not cache a file changed within the last 2 s, so `php.ini` sets
`opcache.file_update_protection=0`).

Every crash was SIGSEGV with the same stack:

```
#0  zend_serialize_opcode_handler (op=...) at Zend/zend_vm_execute.h:129380
        op->handler = (zend_vm_opcode_handler_t)(uintptr_t)Z_LVAL_P(zv);
#1  zend_file_cache_serialize_op_array (...) at ext/opcache/zend_file_cache.c:620
#2  zend_file_cache_serialize_hash (...) at ext/opcache/zend_file_cache.c:352
#3  zend_file_cache_serialize (...) at ext/opcache/zend_file_cache.c:1009
#4  zend_file_cache_script_store (script=..., in_shm=true) at ext/opcache/zend_file_cache.c:1183
#5  cache_script_in_shared_memory (...) at ext/opcache/ZendAccelerator.c:1720
#6  persistent_compile_file (...) at ext/opcache/ZendAccelerator.c:2209
#7  zend_execute_script (...) at Zend/zend.c:1990
```

The same crash, with the same stack, happened on Windows x64 with php.net's official 8.5.13 ZTS build, in an
application that embeds PHP with 4 request threads. It crashed in about 1 run in 15 there.

## The fix

`fix.patch` builds the table in `zend_vm_init()` in ZTS builds. `zend_startup()` calls that function on the one thread
that starts PHP, before any request thread exists. The patch changes `Zend/zend_vm_execute.skl` and the
`zend_vm_execute.h` generated from it. Once the table is built at startup, nothing writes to it until shutdown
(`zend_vm_dtor()`).

OPcache's own tests (`make test TESTS=ext/opcache/tests`, 8.5.13 ZTS) give the same result with and without the
patch: 951 passed, 0 failed, 46 skipped (missing extensions, Windows only).

Embedders can work around the bug without patching PHP. After module startup, and before any request thread runs,
serialise one dummy op (see `repro.c`, `--workaround`).
