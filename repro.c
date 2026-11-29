/*
 * Several request threads of one ZTS PHP compile their first scripts at the same moment, with OPcache's file cache
 * on (php.ini). Each stores its script in the file cache, after the shared memory lock is released, and the first
 * serialised opcode handler builds zend_handlers_table without a lock (Zend/zend_vm_execute.skl,
 * init_opcode_serialiser), so a thread can find the table published but not filled yet and crash in
 * zend_serialize_opcode_handler().
 *
 *   repro <threads> [--workaround]
 *
 * --workaround builds the table first, on the main thread, by serialising one dummy op. The scripts are
 * $REPRO_SCRIPTS/script<n>.php (run.sh writes them). Exit code 0: no crash.
 */
#include <sapi/embed/php_embed.h>
#include <zend_vm.h>

#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static pthread_barrier_t start;
static const char *scripts;

static void *request(void *arg)
{
    char path[512];
    snprintf(path, sizeof(path), "%s/script%ld.php", scripts, (long) (intptr_t) arg);

    (void) ts_resource(0);
    SG(options) |= SAPI_OPTION_NO_CHDIR;
    if (php_request_startup() == FAILURE) {
        fprintf(stderr, "a request did not start\n");
        exit(2);
    }
    /* every thread compiles at once */
    pthread_barrier_wait(&start);

    zend_file_handle file;
    zend_stream_init_filename(&file, path);
    php_execute_script(&file);
    zend_destroy_file_handle(&file);

    php_request_shutdown(NULL);
    ts_free_thread();

    return NULL;
}

int main(int argc, char **argv)
{
    int threads = argc > 1 ? atoi(argv[1]) : 8;
    int workaround = argc > 2 && strcmp(argv[2], "--workaround") == 0;
    char *args[] = {"repro", NULL};
    pthread_t *ids = calloc((size_t) threads, sizeof(*ids));

    scripts = getenv("REPRO_SCRIPTS");
    if (threads < 2 || ids == NULL || scripts == NULL) {
        fprintf(stderr, "usage: REPRO_SCRIPTS=<dir> repro <threads, 2 or more> [--workaround]\n");
        return 2;
    }
#if PHP_VERSION_ID < 80500
    /* before 8.5, OPcache runs only under the SAPIs it lists, and embed is not one: take the name of a threaded SAPI
     * that is (only accel_find_sapi() looks at this name) */
    php_embed_module.name = "frankenphp";
#endif
    if (php_embed_init(1, args) == FAILURE) {
        fprintf(stderr, "PHP did not start\n");
        return 2;
    }

    if (workaround) {
        zend_op op;
        memset(&op, 0, sizeof(op));
        op.opcode = ZEND_NOP;
        op.op1_type = IS_UNUSED;
        op.op2_type = IS_UNUSED;
        op.result_type = IS_UNUSED;
        zend_vm_set_opcode_handler(&op);
        zend_serialize_opcode_handler(&op); /* builds zend_handlers_table, on this one thread */
    }

    pthread_barrier_init(&start, NULL, (unsigned) threads);
    for (int i = 0; i < threads; i++) {
        pthread_create(&ids[i], NULL, request, (void *) (intptr_t) i);
    }
    for (int i = 0; i < threads; i++) {
        pthread_join(ids[i], NULL);
    }

    php_embed_shutdown();
    free(ids);

    return 0;
}
